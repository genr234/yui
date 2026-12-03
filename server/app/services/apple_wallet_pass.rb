require "zlib"

# A session ticket as an Apple Wallet pass (.pkpass): pass.json, the images,
# a manifest of their SHA-1 digests and a detached PKCS #7 signature of the
# manifest, zipped. The pass's QR code is the ticket link, so the kiosk camera
# can scan it and a phone that opens it jumps back in.
#
#   APPLE_WALLET_PASS_TYPE_ID  the Pass Type ID, e.g. pass.com.example.yui
#   APPLE_WALLET_TEAM_ID       the Apple developer team id
#   APPLE_WALLET_PEM           the Pass Type ID certificate and its private
#                              key, PEM (or base64 of the PEM). From the .p12
#                              Keychain exports: openssl pkcs12 -legacy -nodes
#   APPLE_WALLET_PEM_PASSWORD  the key's passphrase, when it has one
#   APPLE_WALLET_WWDR          Apple's WWDR intermediate certificate, PEM or
#                              base64 of the .cer
#
# Docs: https://developer.apple.com/documentation/walletpasses/building-a-pass
class AppleWalletPass
  CONTENT_TYPE = "application/vnd.apple.pkpass".freeze
  IMAGES = %w[icon.png icon@2x.png icon@3x.png logo.png logo@2x.png logo@3x.png].freeze
  KEYS = %w[APPLE_WALLET_PASS_TYPE_ID APPLE_WALLET_TEAM_ID APPLE_WALLET_PEM APPLE_WALLET_WWDR].freeze

  def self.configured?(env)
    KEYS.all? { |key| env[key].present? }
  end

  # PEM as given, with literal "\n" turned into line breaks (one-line env
  # values), or the base64 of it.
  def self.pem_text(value)
    text = value.to_s.gsub("\\n", "\n")
    text.include?("-----BEGIN") ? text : Base64.decode64(text)
  end

  def initialize(env:)
    @pass_type = env["APPLE_WALLET_PASS_TYPE_ID"]
    @team = env["APPLE_WALLET_TEAM_ID"]
    pem = self.class.pem_text(env["APPLE_WALLET_PEM"])
    @certificate = OpenSSL::X509::Certificate.new(pem[/-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----/m].to_s)
    @key = OpenSSL::PKey.read(pem[/-----BEGIN [A-Z ]*PRIVATE KEY-----.+?-----END [A-Z ]*PRIVATE KEY-----/m].to_s, env["APPLE_WALLET_PEM_PASSWORD"].to_s)
    @wwdr = OpenSSL::X509::Certificate.new(self.class.pem_text(env["APPLE_WALLET_WWDR"]))
  end

  # The .pkpass bytes.
  def build(ticket, base_url:)
    files = { "pass.json" => JSON.generate(pass_json(ticket, base_url)) }
    IMAGES.each { |name| files[name] = File.binread(Rails.public_path.join("wallet", name)) }
    manifest = JSON.generate(files.transform_values { |data| Digest::SHA1.hexdigest(data) })
    files["manifest.json"] = manifest
    flags = OpenSSL::PKCS7::BINARY | OpenSSL::PKCS7::DETACHED
    files["signature"] = OpenSSL::PKCS7.sign(@certificate, @key, manifest, [ @wwdr ], flags).to_der
    StoredZip.build(files)
  end

  def pass_json(ticket, base_url)
    session = ticket.saved_session
    url = ticket.url(base_url)
    others = ticket.others.map(&:name)
    {
      formatVersion: 1,
      passTypeIdentifier: @pass_type,
      teamIdentifier: @team,
      # Stable per ticket, so saving the session again replaces the pass.
      serialNumber: "yui-#{Digest::SHA256.hexdigest(ticket.token).first(24)}",
      organizationName: "Yui",
      description: "#{session.title}: #{ticket.name}'s ticket",
      logoText: session.app_name.presence || "Yui",
      backgroundColor: rgb(ticket.color_hex),
      foregroundColor: "rgb(255, 255, 255)",
      labelColor: "rgb(255, 255, 255)",
      barcodes: [ { format: "PKBarcodeFormatQR", message: url, messageEncoding: "iso-8859-1", altText: "Player #{ticket.number}" } ],
      eventTicket: {
        headerFields: [ { key: "player", label: "PLAYER", value: ticket.number } ],
        primaryFields: [ { key: "name", label: (ticket.label.presence || "Player #{ticket.number}").upcase, value: ticket.name } ],
        secondaryFields: [ { key: "game", label: "GAME", value: session.title } ],
        auxiliaryFields: [
          ({ key: "party", label: "WITH", value: others.to_sentence } if others.any?),
          { key: "saved", label: "SAVED", value: session.played_at.iso8601, dateStyle: "PKDateStyleMedium", timeStyle: "PKDateStyleNone" }
        ].compact,
        backFields: [
          { key: "how", label: "Jump back in", value: "At the kiosk, tap Scan ticket and hold this pass up to the camera. Then everyone scans their own code and you carry on where you left off." },
          { key: "link", label: "Your ticket", value: url, attributedValue: "<a href=\"#{url}\">Open your ticket</a>" },
          ({ key: "kiosk", label: "Saved at", value: session.kiosk.name } if session.kiosk)
        ].compact
      }
    }
  end

  private

  def rgb(hex)
    r, g, b = hex.delete_prefix("#").scan(/../).map { |pair| pair.to_i(16) }
    "rgb(#{r}, #{g}, #{b})"
  end
end
