# A snapshot (JPEG) or clip (MP4) a player put online from their phone, at a
# public, unguessable link (/s/:token).
#
# The phone already holds the file (the kiosk sent it over the pad link), so
# the phone uploads it here itself: the kiosk does no extra capture, encoding
# or sending. Phones on the kiosk's own hotspot still share its Wi-Fi and
# internet connection, so uploads come in small chunks and the server paces
# them (#pace_kbps): all uploads from one kiosk together stay under
# KIOSK_BUDGET_KBPS, leaving room for the game and the pad links.
#
# While uploading, the bytes go to a part file; when the last chunk arrives the
# file is checked (it must start like a JPEG or an MP4) and moved to Active
# Storage. Links expire after LIFETIME; the account owner can remove one
# sooner from the account page.
class Share < ApplicationRecord
  KINDS = {
    "photo" => { content_type: "image/jpeg", ext: "jpg", max_bytes: 4.megabytes },
    "clip" => { content_type: "video/mp4", ext: "mp4", max_bytes: 64.megabytes }
  }.freeze
  STATUSES = %w[uploading ready].freeze
  LIFETIME = 30.days
  # Bytes per PUT. Small enough that one chunk never hogs the hotspot.
  CHUNK_BYTES = 256.kilobytes
  # Upload rate shared by every phone uploading through one kiosk, in kbit/s.
  # Overridable with YUI_SHARE_UPLOAD_KBPS (0 turns pacing off).
  KIOSK_BUDGET_KBPS = 3_000
  MIN_PACE_KBPS = 500
  # An upload that hasn't moved for this long no longer counts toward the
  # budget, and after STALE_AGE it is deleted.
  ACTIVE_WINDOW = 15.seconds
  STALE_AGE = 1.hour
  # Most shares one player may make in a session.
  PER_PLAYER_LIMIT = 40
  TOKEN_BYTES = 12

  belongs_to :account
  belongs_to :kiosk
  belongs_to :play_session, optional: true
  belongs_to :player, optional: true
  has_one_attached :media

  validates :token, presence: true, uniqueness: true
  validates :kind, inclusion: { in: KINDS.keys }
  validates :status, inclusion: { in: STATUSES }
  validates :byte_size, numericality: { only_integer: true, greater_than: 0 }
  validate :byte_size_fits_kind
  validates :width, :height, numericality: { only_integer: true, in: 1..8192 }, allow_nil: true
  validates :secs, numericality: { greater_than: 0, less_than_or_equal_to: 120 }, allow_nil: true

  before_validation :assign_defaults, on: :create
  after_destroy_commit :remove_part_file

  scope :ready, -> { where(status: "ready") }
  scope :uploading, -> { where(status: "uploading") }
  scope :live, -> { ready.where("shares.expires_at > ?", Time.current) }
  scope :expired, -> { where(expires_at: ..Time.current) }
  scope :stale_uploads, -> { uploading.where(updated_at: ...STALE_AGE.ago) }

  def self.budget_kbps
    ENV.fetch("YUI_SHARE_UPLOAD_KBPS", KIOSK_BUDGET_KBPS).to_i
  end

  def self.part_dir
    Rails.root.join(Rails.env.test? ? "tmp" : "storage", "share_uploads")
  end

  def to_param
    token
  end

  def photo? = kind == "photo"
  def clip? = kind == "clip"
  def ready? = status == "ready"
  def expired? = expires_at <= Time.current

  def ext
    KINDS.fetch(kind)[:ext]
  end

  def filename
    "yui-#{kind}-#{created_at.strftime('%Y%m%d-%H%M%S')}.#{ext}"
  end

  def part_path
    self.class.part_dir.join("#{token}.part")
  end

  # The pace this upload should keep, in kbit/s: the kiosk's budget split
  # between its uploads that moved recently. nil when pacing is off.
  def pace_kbps
    budget = self.class.budget_kbps
    return nil if budget <= 0

    active = Share.uploading.where(kiosk_id: kiosk_id).where(updated_at: ACTIVE_WINDOW.ago..).where.not(id: id).count + 1
    [ budget / active, MIN_PACE_KBPS ].max
  end

  class OffsetMismatch < StandardError; end
  class BadFile < StandardError; end

  # Appends one chunk at `offset`. Returns true once the whole file is in and
  # the share is ready. A chunk at an offset other than what's stored raises
  # OffsetMismatch (the phone resumes from #received_bytes).
  def append_chunk!(offset, data)
    raise OffsetMismatch if offset != received_bytes || data.bytesize.zero?
    raise BadFile, "too_large" if received_bytes + data.bytesize > byte_size || data.bytesize > CHUNK_BYTES

    FileUtils.mkdir_p(self.class.part_dir)
    File.open(part_path, offset.zero? ? "wb" : "r+b") do |f|
      f.seek(offset)
      f.write(data)
      f.truncate(offset + data.bytesize)
    end
    self.received_bytes = offset + data.bytesize
    finish! if received_bytes == byte_size
    save!
    ready?
  end

  def as_pad_json(base_url:)
    {
      token: token,
      status: status,
      received_bytes: received_bytes,
      byte_size: byte_size,
      chunk_bytes: CHUNK_BYTES,
      pace_kbps: ready? ? nil : pace_kbps,
      url: "#{base_url}/s/#{token}",
      expires_at: expires_at.iso8601
    }
  end

  private

  def assign_defaults
    self.token ||= SecureRandom.urlsafe_base64(TOKEN_BYTES)
    self.content_type ||= KINDS[kind]&.fetch(:content_type)
    self.expires_at ||= LIFETIME.from_now
  end

  def byte_size_fits_kind
    spec = KINDS[kind]
    return unless spec && byte_size

    errors.add(:byte_size, "is too large") if byte_size > spec[:max_bytes]
  end

  def finish!
    File.open(part_path, "rb") do |f|
      raise BadFile, "not_#{kind}" unless looks_right?(f.read(12).to_s.b)

      f.rewind
      # Upload now, while the file is open (attach(io:) would upload after commit).
      blob = ActiveStorage::Blob.create_and_upload!(io: f, filename: filename, content_type: content_type, identify: false)
      media.attach(blob)
    end
    self.status = "ready"
    remove_part_file
  end

  def looks_right?(head)
    case kind
    when "photo" then head.start_with?("\xFF\xD8\xFF".b)
    when "clip" then head.byteslice(4, 4) == "ftyp"
    end
  end

  def remove_part_file
    FileUtils.rm_f(part_path)
  end
end
