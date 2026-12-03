require "net/http"

class WalletWalletPass
  ENDPOINT = URI("https://api.walletwallet.dev/api/passes").freeze
  COLORS = %w[blue green red purple orange].freeze

  def initialize(api_key:, http: method(:post), cache: Rails.cache)
    @key = api_key
    @http = http
    @cache = cache
  end

  def issue(ticket, base_url:)
    url = ticket.url(base_url)
    session = ticket.saved_session
    expires_at = session.played_at + SavedSession::LIFETIME
    return if expires_at <= Time.current

    # Both buttons use one issuance. The cache key does not expose the ticket URL.
    @cache.fetch("walletwallet/v1/#{Digest::SHA256.hexdigest(url)}", expires_at: expires_at, skip_nil: true) do
      status, body = @http.call(ENDPOINT, { "Authorization" => "Bearer #{@key}", "Content-Type" => "application/json" }, {
        barcodeFormat: "QR", barcodeValue: url, barcodeAltText: "Player #{ticket.number}",
        organizationName: "Yui", logoText: "Yui", sharingProhibited: true,
        primaryFields: [ { label: ticket.label.presence || "Player #{ticket.number}", value: ticket.name } ],
        secondaryFields: [ { label: "Game", value: session.title } ],
        colorPreset: COLORS.include?(ticket.color) ? ticket.color : "dark",
        expirationDate: expires_at.iso8601
      }.to_json)
      if status.to_i.between?(200, 299)
        decode(body)
      else
        Rails.logger.warn("walletwallet: HTTP #{status.to_i}")
        nil
      end
    end
  rescue IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError,
    Net::HTTPBadResponse, JSON::ParserError, URI::InvalidURIError, ArgumentError => error
    # Provider errors may include the QR value. Do not log the body or exception message.
    Rails.logger.warn("walletwallet: #{error.class}")
    nil
  end

  private

  def decode(body)
    data = JSON.parse(body)
    return unless data.is_a?(Hash)

    apple = Base64.strict_decode64(data["applePass"].to_s)
    google = URI.parse(data["googleSaveUrl"].to_s)
    return unless apple.start_with?("PK\x03\x04".b) && google.is_a?(URI::HTTPS) &&
      google.host == "pay.google.com" && google.port == 443 && !google.userinfo &&
      google.path.match?(%r{\A/gp/v/save/[A-Za-z0-9_.-]+\z})

    { apple: apple, google: google.to_s }
  end

  def post(uri, headers, body)
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5, write_timeout: 3) do |http|
      http.post(uri.path, body, headers)
    end
    [ response.code, response.body ]
  end
end
