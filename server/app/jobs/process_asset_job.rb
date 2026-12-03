# Runs once an upload is complete: hashes the file, runs the asset analyzers on games
# (see AssetAnalyzers), marks the asset ready and tells every kiosk on the account to
# reconcile. `base_url` (e.g. "https://yui.example.com") makes cover_url absolute.
class ProcessAssetJob < ApplicationJob
  queue_as :default

  READ_CHUNK = 4.megabytes

  def perform(asset_id, base_url = nil)
    asset = Asset.find_by(id: asset_id)
    return if asset.nil? || !asset.processing?

    path = asset.file_path
    raise "File is missing" unless path.file?

    size = path.size
    raise "File is #{size} bytes, expected #{asset.byte_size}" if size != asset.byte_size

    asset.sha256 = sha256_of(path)
    analyze_game(asset, path, base_url) if asset.game?
    analyze_media(asset, path, base_url) if asset.kind == "media"
    index_graphic_packs(asset, path) if asset.kind == "runtime"
    index_dolphin_patch(asset, path) if asset.kind == "runtime"
    validate_lossless_scaling(path) if asset.kind == "runtime" && asset.metadata["runtime"] == "lossless-scaling"
    asset.status = "ready"
    asset.error = nil
    asset.save!
    asset.request_kiosk_reconcile!
  rescue StandardError => error
    raise if asset.nil?

    Rails.logger.error("[ProcessAssetJob] asset #{asset.id}: #{error.class}: #{error.message}")
    asset.reload.update!(status: "failed", error: error.message.truncate(500)) if Asset.exists?(asset.id)
  end

  private

  def sha256_of(path)
    digest = Digest::SHA256.new
    buffer = +""
    File.open(path, "rb") do |file|
      digest.update(buffer) while file.read(READ_CHUNK, buffer)
    end
    digest.hexdigest
  end

  def analyze_game(asset, path, base_url)
    result = AssetAnalyzers.analyze_game(path, base_url)
    # Metadata already on the asset (e.g. an imported game's platform) beats the defaults;
    # an analyzer that recognises the file beats both.
    asset.metadata = AssetAnalyzers::GAME_DEFAULTS.merge(asset.metadata.to_h).merge(result&.metadata || {})
    # The uploader's own title wins; otherwise use what the analyzer found.
    asset.title = result.title if result&.title && asset.title == default_title(asset)
  end

  def analyze_media(asset, path, base_url)
    result = AssetAnalyzers.analyze_media(path, base_url)
    return if result.nil?

    asset.metadata = asset.metadata.to_h.merge(result.metadata)
    asset.title = result.title if result.title && asset.title == default_title(asset)
  end

  # A zip uploaded as the cemu-graphic-packs runtime, or as a runtime with no name that holds
  # graphic packs, gets its pack index written beside it (CemuGraphicPacks).
  def index_graphic_packs(asset, path)
    metadata = asset.metadata.to_h
    named = metadata["runtime"] == CemuGraphicPacks::RUNTIME
    return unless named || (metadata["runtime"].blank? && metadata["archive"] == "zip")

    packs = begin
      CemuGraphicPacks.index_zip(path)
    rescue Zip::Error
      raise if named
      []
    end
    if packs.empty?
      raise "No Cemu graphic packs (rules.txt files) found in this zip" if named
      return
    end

    CemuGraphicPacks.write_index(asset, packs)
    version = metadata["version"].presence || asset.filename[/\d+/] || "1"
    asset.metadata = metadata.merge("runtime" => CemuGraphicPacks::RUNTIME, "version" => version, "packs" => packs.size)
  end

  def index_dolphin_patch(asset, path)
    metadata = asset.metadata.to_h
    match = DolphinPatch::FILE_NAME.match(asset.filename)
    named = metadata["runtime"] == DolphinPatch::RUNTIME
    return unless named || (metadata["runtime"].blank? && match)
    raise "Use a Dolphin GameINI named after its six-character disc ID (for example, RMCE01.ini)" unless match

    raise "No enabled Gecko codes found in the GameINI" unless DolphinPatch.read(path)

    asset.metadata = metadata.merge("runtime" => DolphinPatch::RUNTIME, "game_id" => match[1].upcase)
  end

  def default_title(asset)
    Asset.default_title(asset.filename)
  end

  def validate_lossless_scaling(path)
    valid = path.extname.casecmp?(".zip") && Zip::File.open(path) do |zip|
      zip.find_entry("LosslessScaling.exe")&.file? && zip.find_entry("Lossless.dll")&.file?
    end
    raise "Upload a ZIP with LosslessScaling.exe and Lossless.dll at the archive root" unless valid
  rescue Zip::Error
    raise "Upload a valid Lossless Scaling ZIP"
  end
end
