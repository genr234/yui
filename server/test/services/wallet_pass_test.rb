require "test_helper"

class WalletPassTest < ActiveSupport::TestCase
  include PlaySessionTestHelper

  setup do
    play_session = start_session(create_kiosk(name: "Lobby"))
    ann, = join_player(play_session, name: "Ann", color: "purple")
    bo, = join_player(play_session, name: "Bo", color: "green")
    saved = SavedSession.save_from!(play_session, app_id: "dev.genr.wii-arcade", app_name: "Wii Arcade", key: "asset-7",
      title: "Mario Kart Wii", seats: [ { player_id: ann.id, label: "Wii Remote 1" }, { player_id: bo.id } ])
    @ticket = saved.tickets.first
    @url = "https://yui.example/t/#{@ticket.token}"
  end

  # A self-signed stand-in for Apple's Pass Type ID certificate and WWDR.
  def apple_env
    key = OpenSSL::PKey::RSA.new(2048)
    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = 1
    cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=Pass Type ID: pass.example.yui")
    cert.public_key = key.public_key
    cert.not_before = 1.day.ago
    cert.not_after = 1.year.from_now
    cert.sign(key, OpenSSL::Digest.new("SHA256"))
    @apple_cert = cert
    { "APPLE_WALLET_PASS_TYPE_ID" => "pass.example.yui", "APPLE_WALLET_TEAM_ID" => "TEAM123",
      "APPLE_WALLET_PEM" => Base64.strict_encode64(cert.to_pem + key.private_to_pem), "APPLE_WALLET_WWDR" => cert.to_pem }
  end

  # Entries of a stored (uncompressed) zip, read from its local headers.
  def unzip(bytes)
    files = {}
    offset = 0
    while bytes.byteslice(offset, 4) == [ 0x04034b50 ].pack("V")
      size = bytes.byteslice(offset + 18, 4).unpack1("V")
      name_length = bytes.byteslice(offset + 26, 2).unpack1("v")
      name = bytes.byteslice(offset + 30, name_length)
      files[name] = bytes.byteslice(offset + 30 + name_length, size)
      offset += 30 + name_length + size
    end
    files
  end

  test "the Apple pass is a signed bundle whose QR code is the ticket link" do
    env = apple_env
    assert AppleWalletPass.configured?(env)

    files = unzip(AppleWalletPass.new(env: env).build(@ticket, base_url: "https://yui.example"))

    assert_equal %w[icon.png icon@2x.png icon@3x.png logo.png logo@2x.png logo@3x.png manifest.json pass.json signature], files.keys.sort
    manifest = JSON.parse(files["manifest.json"])
    (files.keys - %w[manifest.json signature]).each do |name|
      assert_equal Digest::SHA1.hexdigest(files[name]), manifest[name], name
    end
    signature = OpenSSL::PKCS7.new(files["signature"])
    store = OpenSSL::X509::Store.new
    store.add_cert(@apple_cert)
    assert signature.verify([], store, files["manifest.json"], OpenSSL::PKCS7::DETACHED | OpenSSL::PKCS7::BINARY)

    pass = JSON.parse(files["pass.json"])
    assert_equal @url, pass.dig("barcodes", 0, "message")
    assert_equal "Ann", pass.dig("eventTicket", "primaryFields", 0, "value")
    assert_equal "WII REMOTE 1", pass.dig("eventTicket", "primaryFields", 0, "label")
    assert_equal "rgb(101, 88, 216)", pass["backgroundColor"] # purple
    assert_equal "Bo", pass.dig("eventTicket", "auxiliaryFields", 0, "value")
  end

  test "the Google pass is a JWT signed by the service account" do
    key = OpenSSL::PKey::RSA.new(2048)
    env = { "GOOGLE_WALLET_ISSUER_ID" => "3388", "GOOGLE_WALLET_SERVICE_ACCOUNT" => { client_email: "yui@example.iam", private_key: key.to_pem }.to_json }

    url = GoogleWalletPass.new(env: env).save_url(@ticket, base_url: "https://yui.example")

    assert url.start_with?(GoogleWalletPass::SAVE_URL)
    header, claims, signature = url.delete_prefix(GoogleWalletPass::SAVE_URL).split(".")
    assert key.public_key.verify(OpenSSL::Digest.new("SHA256"), Base64.urlsafe_decode64(signature), "#{header}.#{claims}")
    payload = JSON.parse(Base64.urlsafe_decode64(claims))
    assert_equal [ "yui@example.iam", "google", "savetowallet" ], payload.values_at("iss", "aud", "typ")
    object = payload.dig("payload", "genericObjects", 0)
    assert object["id"].start_with?("3388.yui-")
    assert_not_includes object["id"], @ticket.token
    assert_equal @url, object.dig("barcode", "value")
    assert_equal "Ann", object.dig("header", "defaultValue", "value")
    assert_equal "#6558d8", object["hexBackgroundColor"]
  end

  test "WalletWallet issues both passes from the ticket URL and reuses them on repeat requests" do
    apple = "PK\x03\x04signed-pass".b
    google = "https://pay.google.com/gp/v/save/test.jwt.sig"
    requests = []
    http = ->(uri, headers, body) do
      requests << [ uri.to_s, headers, JSON.parse(body) ]
      [ "200", { applePass: Base64.strict_encode64(apple), googleSaveUrl: google }.to_json ]
    end
    provider = WalletWalletPass.new(api_key: "test-key", http: http, cache: ActiveSupport::Cache::MemoryStore.new)

    2.times do
      assert_equal({ apple: apple, google: google }, provider.issue(@ticket, base_url: "https://yui.example"))
    end
    assert_equal 1, requests.size
    uri, headers, payload = requests.first
    assert_equal "https://api.walletwallet.dev/api/passes", uri
    assert_equal "Bearer test-key", headers["Authorization"]
    assert_equal [ "QR", @url, "purple", true ], payload.values_at("barcodeFormat", "barcodeValue", "colorPreset", "sharingProhibited")
    assert_equal({ "label" => "Wii Remote 1", "value" => "Ann" }, payload.fetch("primaryFields").first)
    assert_equal (@ticket.saved_session.played_at + SavedSession::LIFETIME).iso8601, payload["expirationDate"]
  end

  test "WalletWallet failure or an unexpected redirect does not poison the cache" do
    apple = "PK\x03\x04signed-pass".b
    google = "https://pay.google.com/gp/v/save/test.jwt.sig"
    replies = [
      [ "429", "{}" ],
      [ "200", { applePass: Base64.strict_encode64(apple), googleSaveUrl: "https://pay.google.com.example/gp/v/save/test" }.to_json ],
      [ "200", { applePass: Base64.strict_encode64(apple), googleSaveUrl: google }.to_json ]
    ]
    provider = WalletWalletPass.new(api_key: "test-key", http: ->(*) { replies.shift }, cache: ActiveSupport::Cache::MemoryStore.new)

    2.times { assert_nil provider.issue(@ticket, base_url: "https://yui.example") }
    assert_equal({ apple: apple, google: google }, provider.issue(@ticket, base_url: "https://yui.example"))
  end
end
