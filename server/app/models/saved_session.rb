# A game session a kiosk saved so the same group can pick it up later: the
# app, its own resume data (which game, which round), and one SessionTicket
# per player with their name, colour, avatar, seat and the app's label for it
# ("Wii Remote 1").
#
# The kiosk saves from its active play session, naming players; their
# details are read here, so a kiosk can't make up a ticket for someone who
# wasn't there. Saving again with the same saved session updates it, and a
# player who already holds one of its tickets keeps that ticket (and its
# token, so a Wallet pass stays good).
#
# Restoring: the kiosk marks the saved session as restoring in its play
# session (#restore_in!) and shows each ticket's QR. A phone that opens one
# joins as that ticket's player (PlaySession#claim_ticket!).
class SavedSession < ApplicationRecord
  # Unplayed for this long, a saved session is deleted with its tickets.
  LIFETIME = 90.days
  # The newest this many per account are kept.
  MAX_PER_ACCOUNT = 60
  MAX_SEATS = 8
  RESUME_MAX_BYTES = 16.kilobytes
  SEAT_DATA_MAX_BYTES = 2.kilobytes
  TITLE_MAX = 80
  LABEL_MAX = 40
  KEY_FORMAT = /\A[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\z/

  class InvalidSave < StandardError; end

  belongs_to :account
  belongs_to :kiosk, optional: true
  belongs_to :restoring_play_session, class_name: "PlaySession", optional: true
  has_many :tickets, -> { order(:position) }, class_name: "SessionTicket", dependent: :destroy, inverse_of: :saved_session

  validates :app_id, presence: true, format: { with: ProfileGrant::APP_ID_FORMAT }
  validates :key, presence: true, format: { with: KEY_FORMAT }
  validates :title, presence: true, length: { maximum: TITLE_MAX }
  validates :app_name, length: { maximum: TITLE_MAX }, allow_nil: true
  validates :art_url, length: { maximum: 2048 }, format: { with: %r{\Ahttps?://\S+\z} }, allow_nil: true
  validate :resume_fits

  normalizes :title, :app_name, with: ->(value) { value.to_s.strip.first(TITLE_MAX).presence }

  scope :recent, -> { order(played_at: :desc, id: :desc) }
  scope :expired, -> { where(played_at: ...LIFETIME.ago) }

  # Saves (or, with `saved_session`, updates) from the players of an active
  # play session. `seats` is [{ player_id:, label:, data: }] in the order the
  # app wants them (player 1 first). Returns the saved session; raises
  # InvalidSave or ActiveRecord::RecordInvalid.
  def self.save_from!(play_session, app_id:, key:, title:, seats:, app_name: nil, art_url: nil, resume: nil, saved_session: nil)
    seats = Array(seats)
    raise InvalidSave, "no_seats" if seats.empty?
    raise InvalidSave, "too_many_seats" if seats.size > MAX_SEATS

    players = seats.map do |seat|
      player = play_session.players.active.find_by(id: seat_value(seat, :player_id))
      raise InvalidSave, "unknown_player" unless player

      player
    end
    raise InvalidSave, "duplicate_player" if players.uniq.size != players.size

    account = play_session.kiosk.account
    saved = saved_session || account.saved_sessions.new
    saved = nil if saved.persisted? && saved.app_id != app_id.to_s
    raise InvalidSave, "not_found" unless saved

    transaction do
      saved.assign_attributes(
        kiosk: play_session.kiosk, app_id: app_id.to_s, app_name: app_name, key: key.to_s,
        title: title, art_url: web_url_or_nil(art_url), resume: encode_json(resume), played_at: Time.current
      )
      saved.save!
      kept = []
      seats.each_with_index do |seat, position|
        player = players[position]
        ticket = player.session_ticket if player.session_ticket&.saved_session_id == saved.id
        ticket ||= saved.tickets.build
        ticket.assign_attributes(
          position: position, name: player.name, color: player.color, avatar: player.avatar,
          slot: player.slot, host: player.host, label: seat_value(seat, :label).presence&.to_s&.first(LABEL_MAX),
          data: seat_data(seat)
        )
        ticket.save!
        player.update!(session_ticket: ticket) if player.session_ticket_id != ticket.id
        kept << ticket.id
      end
      saved.tickets.where.not(id: kept).destroy_all
      saved.tickets.reset
    end
    saved.prune_account!
    saved
  end

  def self.seat_value(seat, name)
    seat.respond_to?(:[]) ? (seat[name] || seat[name.to_s]) : nil
  end

  def self.seat_data(seat)
    value = seat_value(seat, :data)
    return nil if value.nil?

    json = JSON.generate(value)
    raise InvalidSave, "seat_data_too_large" if json.bytesize > SEAT_DATA_MAX_BYTES

    json
  end

  def self.encode_json(value)
    value.nil? ? nil : JSON.generate(value)
  end

  def self.web_url_or_nil(url)
    text = url.to_s.strip
    text.match?(%r{\Ahttps?://\S+\z}) && text.length <= 2048 ? text : nil
  end

  def parsed_resume
    resume.present? ? JSON.parse(resume) : nil
  end

  # Shows this saved session's "Welcome back" screen in the play session:
  # its tickets can be claimed there now. A play session restores one saved
  # session at a time.
  def restore_in!(play_session)
    transaction do
      SavedSession.where(restoring_play_session_id: play_session.id).where.not(id: id).update_all(restoring_play_session_id: nil)
      update!(restoring_play_session: play_session)
    end
  end

  def restoring_in?(play_session)
    play_session&.active? && restoring_play_session_id == play_session.id
  end

  # Keeps the newest MAX_PER_ACCOUNT of the account's saved sessions.
  def prune_account!
    stale = account.saved_sessions.recent.offset(MAX_PER_ACCOUNT).pluck(:id)
    SavedSession.where(id: stale).destroy_all if stale.any?
  end

  # For the kiosk: everything needed to show it in Jump back in and restore
  # it. With a play session, each ticket says which player claimed it there.
  def as_kiosk_json(base_url:, play_session: nil)
    claims = play_session ? play_session.players.active.where(session_ticket_id: tickets.map(&:id)).pluck(:session_ticket_id, :id).to_h : {}
    {
      id: id.to_s,
      app_id: app_id,
      app_name: app_name,
      key: key,
      title: title,
      art_url: art_url,
      resume: parsed_resume,
      played_at: played_at.iso8601,
      kiosk_name: kiosk&.name,
      restoring: restoring_in?(play_session),
      tickets: tickets.map { |ticket| ticket.as_kiosk_json(base_url: base_url).merge(claimed_by: claims[ticket.id]&.to_s) }
    }
  end

  private

  def resume_fits
    errors.add(:resume, "is too large") if resume.to_s.bytesize > RESUME_MAX_BYTES
  end
end
