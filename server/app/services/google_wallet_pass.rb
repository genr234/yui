# A session ticket as a Google Wallet pass: the "Save to Google Wallet" link
# carries a generic pass (and its class) in a JWT signed with a service
# account key, so nothing is created ahead of time. The pass's QR code is the
# ticket link, like the Apple pass.
#
#   GOOGLE_WALLET_ISSUER_ID        the Wallet issuer id (Google Pay & Wallet console)
#   GOOGLE_WALLET_SERVICE_ACCOUNT  the service account's JSON key, or base64 of it
#
# Docs: https://developers.google.com/wallet/generic/web
class GoogleWalletPass
  SAVE_URL = "https://pay.google.com/gp/v/save/".freeze

  def self.configured?(env)
    env["GOOGLE_WALLET_ISSUER_ID"].present? && env["GOOGLE_WALLET_SERVICE_ACCOUNT"].present?
  end

  def initialize(env:)
    @issuer = env["GOOGLE_WALLET_ISSUER_ID"]
    raw = env["GOOGLE_WALLET_SERVICE_ACCOUNT"].to_s.strip
    account = JSON.parse(raw.start_with?("{") ? raw : Base64.decode64(raw))
    @email = account.fetch("client_email")
    @key = OpenSSL::PKey::RSA.new(account.fetch("private_key"))
  end

  def save_url(ticket, base_url:)
    SAVE_URL + jwt(ticket, base_url)
  end

  def jwt(ticket, base_url)
    claims = {
      iss: @email,
      aud: "google",
      typ: "savetowallet",
      iat: Time.current.to_i,
      origins: [ base_url ],
      payload: { genericClasses: [ { id: class_id } ], genericObjects: [ object(ticket, base_url) ] }
    }
    input = [ { alg: "RS256", typ: "JWT" }, claims ].map { |part| encode(JSON.generate(part)) }.join(".")
    "#{input}.#{encode(@key.sign(OpenSSL::Digest.new("SHA256"), input))}"
  end

  def object(ticket, base_url)
    session = ticket.saved_session
    url = ticket.url(base_url)
    others = ticket.others.map(&:name)
    {
      id: "#{@issuer}.yui-#{Digest::SHA256.hexdigest(ticket.token).first(32)}",
      classId: class_id,
      state: "ACTIVE",
      genericType: "GENERIC_TYPE_UNSPECIFIED",
      hexBackgroundColor: ticket.color_hex,
      logo: image("#{base_url}/wallet/badge.png", "Yui"),
      cardTitle: text(session.app_name.presence || "Yui"),
      subheader: text(ticket.label.presence || "Player #{ticket.number}"),
      header: text(ticket.name),
      textModulesData: [
        { id: "game", header: "Game", body: session.title },
        ({ id: "party", header: "With", body: others.to_sentence } if others.any?)
      ].compact,
      barcode: { type: "QR_CODE", value: url, alternateText: "Player #{ticket.number}" },
      linksModuleData: { uris: [ { id: "ticket", uri: url, description: "Open your ticket" } ] },
      heroImage: (image(session.art_url, session.title) if session.art_url.to_s.start_with?("https://"))
    }.compact
  end

  private

  def class_id
    "#{@issuer}.yui-session-ticket"
  end

  def text(value)
    { defaultValue: { language: "en", value: value.to_s } }
  end

  def image(uri, description)
    { sourceUri: { uri: uri }, contentDescription: text(description) }
  end

  def encode(bytes)
    Base64.urlsafe_encode64(bytes, padding: false)
  end
end
