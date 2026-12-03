require "test_helper"

class SharesTest < ActionDispatch::IntegrationTest
  include PlaySessionTestHelper

  setup do
    PlayController.cache_store.clear
    @play_session = start_session
    @player, token = join_player(@play_session)
    cookies[PlayController::PLAYER_COOKIE] = signed_player_cookie(@player, token)
  end

  teardown do
    Share.find_each(&:destroy)
  end

  def json
    JSON.parse(response.body)
  end

  def jpeg_bytes(size = 1000)
    "\xFF\xD8\xFF\xE0".b + ("x" * (size - 4)).b
  end

  def mp4_bytes(size = 1000)
    "\x00\x00\x00\x18ftypisom".b + ("y" * (size - 12)).b
  end

  def create_share(kind: "photo", byte_size: 1000, **extra)
    post "/play/#{@play_session.code}/shares", params: { kind: kind, byte_size: byte_size, **extra }, as: :json
  end

  def put_chunk(token, offset, data, headers: { "X-Yui-Pad" => "1" })
    put "/play/#{@play_session.code}/shares/#{token}?offset=#{offset}",
      params: data, headers: { "Content-Type" => "application/octet-stream", **headers }
  end

  test "a photo uploads in chunks and gets a public page" do
    bytes = jpeg_bytes(Share::CHUNK_BYTES + 500)
    create_share(byte_size: bytes.bytesize, width: 640, height: 360)
    assert_response :created
    token = json["token"]
    assert_match %r{/s/#{token}\z}, json["url"]
    assert_equal Share::CHUNK_BYTES, json["chunk_bytes"]
    assert json["pace_kbps"].positive?

    put_chunk(token, 0, bytes.byteslice(0, Share::CHUNK_BYTES))
    assert_response :success
    assert_equal "uploading", json["status"]
    assert_equal Share::CHUNK_BYTES, json["received_bytes"]

    put_chunk(token, Share::CHUNK_BYTES, bytes.byteslice(Share::CHUNK_BYTES..))
    assert_response :success
    assert_equal "ready", json["status"]

    share = Share.find_by!(token: token)
    assert share.media.attached?
    assert_equal bytes, share.media.download
    assert_not File.exist?(share.part_path)
    assert_equal "Ann", share.player_name

    get "/s/#{token}"
    assert_response :success
    assert_includes response.body, %(property="og:image")
    assert_includes response.body, "Shared by Ann"

    get "/s/#{token}/media"
    assert_response :success
    assert_equal "image/jpeg", response.media_type
    assert_equal bytes, response.body
  end

  test "a clip is served with byte ranges so videos can seek" do
    bytes = mp4_bytes(2000)
    create_share(kind: "clip", byte_size: bytes.bytesize, secs: 12.5)
    token = json["token"]
    put_chunk(token, 0, bytes)
    assert_equal "ready", json["status"]

    get "/s/#{token}/media", headers: { "Range" => "bytes=0-99" }
    assert_response :partial_content
    assert_equal bytes.byteslice(0, 100), response.body
    assert_equal "inline", response.headers["Content-Disposition"].split(";").first

    get "/s/#{token}"
    assert_includes response.body, %(property="og:video")
    assert_includes response.body, "<video"

    get "/s/#{token}/download"
    assert_response :success
    assert_match(/\Aattachment/, response.headers["Content-Disposition"])
  end

  test "a chunk at the wrong offset is refused with where to resume" do
    create_share(byte_size: 1000)
    token = json["token"]
    put_chunk(token, 0, jpeg_bytes(1000).byteslice(0, 400))
    put_chunk(token, 100, "z" * 100)
    assert_response :conflict
    assert_equal "offset_mismatch", json["error"]
    assert_equal 400, json["received_bytes"]
  end

  test "a file that isn't what it claims is dropped" do
    create_share(kind: "photo", byte_size: 100)
    token = json["token"]
    put_chunk(token, 0, "<html>".b + ("a" * 94))
    assert_response :unprocessable_content
    assert_nil Share.find_by(token: token)
  end

  test "sizes over the kind's limit are refused" do
    create_share(kind: "photo", byte_size: 50.megabytes)
    assert_response :unprocessable_content
  end

  test "chunk uploads need the pad header and the same origin" do
    create_share(byte_size: 1000)
    token = json["token"]
    put_chunk(token, 0, jpeg_bytes, headers: {})
    assert_response :forbidden
    put_chunk(token, 0, jpeg_bytes, headers: { "X-Yui-Pad" => "1", "Origin" => "https://evil.example" })
    assert_response :forbidden
  end

  test "creating a share needs JSON" do
    post "/play/#{@play_session.code}/shares", params: { kind: "photo", byte_size: 10 }
    assert_response :unsupported_media_type
  end

  test "another player cannot touch someone else's share" do
    create_share(byte_size: 1000)
    token = json["token"]
    other, other_token = join_player(@play_session, name: "Bo", color: "red")
    cookies[PlayController::PLAYER_COOKIE] = signed_player_cookie(other, other_token)
    put_chunk(token, 0, jpeg_bytes)
    assert_response :not_found
    delete "/play/#{@play_session.code}/shares/#{token}", headers: { "X-Yui-Pad" => "1" }
    assert_response :not_found
  end

  test "an upload finishes after the session has ended" do
    create_share(byte_size: 1000)
    token = json["token"]
    @play_session.end!
    put_chunk(token, 0, jpeg_bytes)
    assert_response :success
    assert_equal "ready", json["status"]
  end

  test "the player can take their own link down" do
    create_share(byte_size: 1000)
    token = json["token"]
    put_chunk(token, 0, jpeg_bytes)
    delete "/play/#{@play_session.code}/shares/#{token}", headers: { "X-Yui-Pad" => "1" }
    assert_response :no_content
    get "/s/#{token}"
    assert_response :not_found
    assert_includes response.body, "expired"
  end

  test "the account can turn shared links off" do
    @play_session.kiosk.account.update!(shares_enabled: false)
    get "/play/#{@play_session.code}/info"
    assert_equal false, json["shares"]
    create_share
    assert_response :forbidden
    assert_equal "shares_off", json["error"]
  end

  test "info says shared links are on by default" do
    get "/play/#{@play_session.code}/info"
    assert_equal true, json["shares"]
  end

  test "the kiosk's upload budget is split between phones uploading at once" do
    create_share(byte_size: 1000)
    first = Share.find_by!(token: json["token"])
    assert_equal Share.budget_kbps, first.pace_kbps

    other, = join_player(@play_session, name: "Bo", color: "red")
    Share.create!(account: first.account, kiosk: first.kiosk, player: other, kind: "photo", byte_size: 10)
    assert_equal Share.budget_kbps / 2, first.reload.pace_kbps
  end

  test "expired links stop working and are purged" do
    create_share(byte_size: 1000)
    token = json["token"]
    put_chunk(token, 0, jpeg_bytes)
    share = Share.find_by!(token: token)
    share.update!(expires_at: 1.minute.ago)

    get "/s/#{token}"
    assert_response :not_found
    get "/s/#{token}/media"
    assert_response :not_found

    PurgeSharesJob.perform_now
    assert_nil Share.find_by(token: token)
  end

  test "stale uploads are purged with their part file" do
    create_share(byte_size: 1000)
    token = json["token"]
    put_chunk(token, 0, jpeg_bytes.byteslice(0, 10))
    share = Share.find_by!(token: token)
    assert File.exist?(share.part_path)
    share.update_column(:updated_at, 2.hours.ago)

    PurgeSharesJob.perform_now
    assert_nil Share.find_by(token: token)
    assert_not File.exist?(share.part_path)
  end
end
