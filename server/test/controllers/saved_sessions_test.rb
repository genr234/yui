require "test_helper"

# Session tickets end to end: the kiosk saves who is playing, each phone gets
# its ticket, and later the kiosk brings the group back and phones open their
# tickets to rejoin as themselves.
class SavedSessionsTest < ActionDispatch::IntegrationTest
  include PlaySessionTestHelper
  include ActionCable::TestHelper

  setup do
    PlayController.cache_store.clear
    @token = SecureRandom.hex(8)
    @kiosk = create_kiosk(token: @token)
    @play_session = start_session(@kiosk)
    @ann, = join_player(@play_session, name: "Ann", color: "red", avatar: "🐸")
    @bo, = join_player(@play_session, name: "Bo", color: "green")
  end

  def kiosk_headers
    { "Authorization" => "Bearer #{@token}" }
  end

  def json
    JSON.parse(response.body)
  end

  def save_session(**extra)
    post "/api/kiosk/play_sessions/#{@play_session.id}/saved_sessions", headers: kiosk_headers, as: :json, params: {
      app_id: "dev.genr.wii-arcade", app_name: "Wii Arcade", key: "asset-7", title: "Mario Kart Wii",
      resume: { assetId: "7", saved: true },
      seats: [ { player_id: @ann.id, label: "Wii Remote 1", data: { remote: 0 } }, { player_id: @bo.id, label: "Wii Remote 2", data: { remote: 1 } } ]
    }.merge(extra)
  end

  test "saving hands each player their own ticket" do
    assert_broadcasts(PlaySessionChannel.broadcasting_for(@ann), 1) do
      save_session(show: true)
    end

    assert_response :created
    assert_equal [ "Ann", "Bo" ], json["tickets"].map { |t| t["name"] }
    assert_equal [ @ann.id.to_s, @bo.id.to_s ], json["tickets"].map { |t| t["claimed_by"] }
    message = broadcasts(PlaySessionChannel.broadcasting_for(@ann)).map { |m| JSON.parse(m) }.last
    assert_equal "ticket", message["type"]
    assert_equal true, message["show"]
    assert_equal "Ann", message.dig("ticket", "name")
    assert_equal [ "Ann", "Bo" ], message.dig("ticket", "party").map { |p| p["name"] }
    assert_equal SavedSession.last.tickets.first.token, message.dig("ticket", "token")
  end

  test "a kiosk can't look up another account's ticket" do
    save_session
    token = json["tickets"].first["url"].split("/").last
    other_token = SecureRandom.hex(8)
    create_kiosk(token: other_token)

    get "/api/kiosk/saved_sessions/ticket/#{token}", headers: { "Authorization" => "Bearer #{other_token}" }
    assert_response :forbidden

    get "/api/kiosk/saved_sessions/ticket/#{token}", headers: kiosk_headers
    assert_response :success
    assert_equal "Mario Kart Wii", json["title"]
  end

  test "the group comes back: each phone opens its ticket and is itself again" do
    save_session
    saved = SavedSession.last
    ann_ticket = saved.tickets.find_by(name: "Ann")
    delete "/api/kiosk/play_sessions/#{@play_session.id}", headers: kiosk_headers

    later = start_session(@kiosk)
    post "/api/kiosk/play_sessions/#{later.id}/restore", headers: kiosk_headers, params: { saved_session_id: saved.id }, as: :json
    assert_response :success
    assert json["restoring"]
    assert_equal [ nil, nil ], json["tickets"].map { |t| t["claimed_by"] }

    # The ticket link (QR on the kiosk, in a Wallet) goes straight to the game.
    get "/t/#{ann_ticket.token}"
    assert_redirected_to "/play/#{later.code}?ticket=#{ann_ticket.token}"

    get "/play/#{later.code}/info", params: { ticket: ann_ticket.token }
    assert_equal "Ann", json.dig("ticket", "name")

    post "/play/#{later.code}/join", params: { ticket: ann_ticket.token }, as: :json
    assert_response :success
    player = json["player"]
    assert_equal [ "Ann", "red", "🐸", 1, true, ann_ticket.id.to_s ],
      player.values_at("name", "color", "avatar", "slot", "host", "ticket_id")

    get "/api/kiosk/saved_sessions/#{saved.id}", headers: kiosk_headers
    assert_equal [ player["id"], nil ], json["tickets"].map { |t| t["claimed_by"] }
  end

  test "a phone without its ticket picks its name on the welcome screen" do
    save_session
    saved = SavedSession.last
    bo_ticket = saved.tickets.find_by(name: "Bo")
    phone, = join_player(@play_session, name: "Somebody", color: "teal")

    post "/api/kiosk/play_sessions/#{@play_session.id}/players/#{phone.id}/ticket", headers: kiosk_headers, params: { ticket_id: bo_ticket.id }, as: :json
    assert_response :not_found, "nothing is being restored yet"

    post "/api/kiosk/play_sessions/#{@play_session.id}/restore", headers: kiosk_headers, params: { saved_session_id: saved.id }, as: :json
    post "/api/kiosk/play_sessions/#{@play_session.id}/players/#{phone.id}/ticket", headers: kiosk_headers, params: { ticket_id: bo_ticket.id }, as: :json

    assert_response :no_content
    assert_equal [ "Bo", "green", bo_ticket.id ], phone.reload.values_at(:name, :color, :session_ticket_id)
    assert_nil @bo.reload.session_ticket_id, "Bo's old phone gave the ticket up"
    assert_not_equal "green", @bo.color, "and its colour"
  end

  test "a ticket from a session that is not being restored here doesn't join" do
    save_session
    ticket = SavedSession.last.tickets.first

    post "/play/#{@play_session.code}/join", params: { ticket: ticket.token }, as: :json

    assert_response :conflict
    assert_equal "ticket_not_here", json["error"]
  end

  test "the ticket page's info says where to play and which wallets are on" do
    save_session
    ticket = SavedSession.last.tickets.last

    get "/t/#{ticket.token}/info"

    assert_response :success
    assert_equal "Bo", json.dig("ticket", "name")
    assert_equal 2, json.dig("ticket", "number")
    assert_nil json["play_code"]
    assert_equal({ "apple" => nil, "google" => nil }, json["wallet"])
    assert_equal "noindex", response.headers["X-Robots-Tag"]

    get "/t/AAAAAAAAAAAAAAAA/info"
    assert_response :not_found
  end

  test "a WalletWallet key saved in Yui enables both ticket links without issuing a pass on page load" do
    save_session
    ticket = SavedSession.last.tickets.first
    sign_in_with_passkey
    patch secrets_path, params: { walletwallet_api_key: "test-key" }
    assert_redirected_to secrets_path
    delete logout_path

    get "/t/#{ticket.token}/info"

    assert_response :success
    assert_equal({ "apple" => "http://www.example.com/t/#{ticket.token}/pass.pkpass",
      "google" => "http://www.example.com/t/#{ticket.token}/google" }, json["wallet"])
    assert_not_includes response.body, "test-key"
    assert_equal "no-store", response.headers["Cache-Control"]
  end
end
