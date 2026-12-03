# One player's place in a SavedSession: who they were (name, colour,
# avatar), their Yui seat, whether they hosted, and the app's label and data
# for them ("Wii Remote 1", { remote: 0 }).
#
# The token is the ticket: /t/<token> is its page on the phone and the QR on
# the kiosk's "Welcome back" screen and on Wallet passes. Whoever opens it
# while the saved session is being restored on a kiosk joins as this player.
class SessionTicket < ApplicationRecord
  TOKEN_BYTES = 12
  TOKEN_FORMAT = /\A[A-Za-z0-9_-]{16}\z/
  # The player colours as the kiosk and pad draw them (platform playerSwatch).
  COLOR_HEX = {
    "blue" => "#2f76dc", "red" => "#d84a4a", "green" => "#1f9d68", "yellow" => "#e2a60f",
    "purple" => "#6558d8", "orange" => "#e5761f", "pink" => "#d64f95", "teal" => "#0f9f8f"
  }.freeze

  belongs_to :saved_session, inverse_of: :tickets
  has_many :players, dependent: :nullify

  validates :token, presence: true, uniqueness: true
  validates :name, presence: true, length: { maximum: Player::NAME_MAX }
  validates :color, inclusion: { in: Player::COLORS }
  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  before_validation :assign_token, on: :create

  def self.find_by_token(token)
    text = token.to_s
    text.match?(TOKEN_FORMAT) ? find_by(token: text) : nil
  end

  def to_param
    token
  end

  def url(base_url)
    "#{base_url}/t/#{token}"
  end

  def parsed_data
    data.present? ? JSON.parse(data) : nil
  end

  # "Player 2", or the app's own label when it has one.
  def number
    position + 1
  end

  def others
    saved_session.tickets.reject { |ticket| ticket.id == id }
  end

  def color_hex
    COLOR_HEX.fetch(color, COLOR_HEX["blue"])
  end

  def as_kiosk_json(base_url:)
    {
      id: id.to_s,
      position: position,
      name: name,
      color: color,
      avatar: avatar,
      slot: slot,
      host: host,
      label: label,
      data: parsed_data,
      url: url(base_url)
    }
  end

  # What the phone shows: this ticket, the game and the rest of the party.
  def as_pad_json(base_url:)
    session = saved_session
    {
      id: id.to_s,
      token: token,
      url: url(base_url),
      name: name,
      color: color,
      avatar: avatar,
      number: number,
      label: label,
      host: host,
      title: session.title,
      app_name: session.app_name,
      art_url: session.art_url,
      kiosk_name: session.kiosk&.name,
      played_at: session.played_at.iso8601,
      party: session.tickets.map { |ticket| { name: ticket.name, color: ticket.color, avatar: ticket.avatar, number: ticket.number, label: ticket.label, you: ticket.id == id } }
    }
  end

  private

  def assign_token
    self.token ||= SecureRandom.urlsafe_base64(TOKEN_BYTES)
  end
end
