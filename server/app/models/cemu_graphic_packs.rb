# Cemu's community graphic packs (github.com/cemu-project/cemu_graphic_packs, CC0): per-game
# resolution, shadow, FPS and workaround packs, each a folder with a rules.txt. The account owner
# uploads the release zip as a `runtime` asset; ProcessAssetJob indexes its rules.txt files into a
# JSON file beside the zip, the account page lists the packs whose titleIds match a Wii U game, and
# the owner's pick is stored on the game as metadata.graphic_packs:
#
#   [ { "path" => "NintendoLand_Resolution", "presets" => { "" => "960x540" } }, ... ]
#
# `path` is the pack's folder inside the zip and `presets` maps a category ("" for none) to a
# preset name. Wii U Arcade places the zip under Cemu's graphicPacks/ folder and enables those
# packs in settings.xml.
#
# rules.txt rules, checked against cemu-project/Cemu tag v2.6:
#   src/util/IniParser/IniParser.cpp      sections, `name = value`, # and ; comments outside quotes,
#                                         one pair of surrounding quotes removed from values
#   src/Cafe/GraphicPack/GraphicPack2.cpp [Definition] first; version <= 2 is a legacy pack Cemu
#                                         skips; rendererFilter; [Preset] name, category, condition,
#                                         default; the default preset of a category is the one with
#                                         default = 1, else the first
require "zip"

module CemuGraphicPacks
  RUNTIME = "cemu-graphic-packs"
  INDEX_FILENAME = ".yui-graphic-packs.json" # an upload's sanitized filename never starts with a dot
  LEGACY_VERSION = 2
  MAX_RULES_BYTES = 256.kilobytes
  MAX_PACKS = 5000
  MAX_SELECTED = 32

  # Packs indexed from the zip at `path`: an array of hashes with "path", "name", "description",
  # "title_ids" (lower-case hex), "vendor" and "categories" ([{ "name", "presets", "default" }]).
  # Packs Cemu would not load on Vulkan are left out. Raises Zip::Error for a file that is not a zip.
  def self.index_zip(path)
    packs = []
    Zip::File.open(path.to_s) do |zip|
      zip.each do |entry|
        break if packs.size >= MAX_PACKS
        next unless entry.file? && entry.size <= MAX_RULES_BYTES

        name = entry.name.tr("\\", "/")
        next unless File.basename(name) == "rules.txt"

        folder = File.dirname(name)
        next unless folder.split("/", -1).all? { |part| part.match?(/\A[\w!&+(), .-]+\z/) && !part.end_with?(".", " ") }

        rules = entry.get_input_stream { |stream| stream.read(MAX_RULES_BYTES + 1) }
        next if !rules || rules.bytesize > MAX_RULES_BYTES

        pack = parse_rules(rules, folder)
        packs << pack if pack
      end
    end
    packs.sort_by { |pack| pack["path"] }
  end

  # One pack from a rules.txt, or nil when Cemu would not load it.
  def self.parse_rules(text, folder)
    sections = ini_sections(text)
    definition_name, definition = sections.first
    return unless definition_name&.casecmp?("Definition")

    version = Integer(definition["version"].to_s, exception: false)
    return if version.nil? || version <= LEGACY_VERSION
    return if definition["rendererfilter"]&.casecmp?("opengl")

    title_ids = definition["titleids"].to_s.split(",").map { |id| id.strip.downcase }.grep(/\A\h{16}\z/)
    return if title_ids.empty?

    categories = []
    sections.each do |section, options|
      next unless section.casecmp?("Preset") && options["name"].present?
      # Conditional presets appear only for some choices of other presets; they are not offered.
      next if options["condition"].present?

      category_name = options["category"].to_s
      category = categories.find { |candidate| candidate["name"] == category_name }
      category ||= { "name" => category_name, "presets" => [], "default" => nil }.tap { |created| categories << created }
      next if category["presets"].include?(options["name"])

      category["presets"] << options["name"]
      category["default"] = options["name"] if options["default"].to_i != 0 && category["default"].nil?
    end
    categories.each { |category| category["default"] ||= category["presets"].first }

    {
      "path" => folder,
      "name" => (definition["path"].presence || definition["name"].presence || folder).to_s.truncate(200),
      "description" => definition["description"].to_s.gsub(/\s+/, " ").strip.truncate(400),
      "title_ids" => title_ids,
      "vendor" => definition["vendorfilter"].presence,
      "categories" => categories
    }
  end

  # [[section name, { lower-case option name => value }], ...] in file order, like Cemu's IniParser.
  def self.ini_sections(text)
    sections = []
    text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("?").delete_prefix("\uFEFF").each_line do |raw|
      line = strip_comment(raw.strip)
      next if line.empty?

      if line.start_with?("[")
        sections << [ line[1..].split("]", 2).first.to_s.strip, {} ]
        next
      end
      name, value = line.split("=", 2)
      next if value.nil? || sections.empty?

      name = name.strip
      value = value.strip
      value = value[1...-1] if value.length >= 2 && value.start_with?("\"") && value.end_with?("\"")
      sections.last[1][name.downcase] ||= value unless name.empty?
    end
    sections
  end

  def self.strip_comment(line)
    quoted = false
    line.each_char.with_index do |char, index|
      quoted = !quoted if char == "\""
      return line[0...index].strip if !quoted && (char == "#" || char == ";")
    end
    line
  end

  def self.graphic_packs_asset?(asset)
    asset.kind == "runtime" && asset.metadata.to_h["runtime"] == RUNTIME
  end

  def self.index_path(asset)
    asset.directory.join(INDEX_FILENAME)
  end

  def self.write_index(asset, packs)
    File.write(index_path(asset), JSON.generate(packs))
  end

  # The newest ready graphic packs upload in `assets` (by version, then id), or nil.
  def self.latest(assets)
    found = assets.select { |asset| asset.ready? && graphic_packs_asset?(asset) }
    found.max_by { |asset| [ Gem::Version.correct?(asset.metadata["version"].to_s) ? Gem::Version.new(asset.metadata["version"].to_s) : Gem::Version.new("0"), asset.id ] }
  end

  # The index of a graphic packs asset; [] when the file is missing or unreadable.
  def self.read_index(asset)
    JSON.parse(File.read(index_path(asset)))
  rescue SystemCallError, JSON::ParserError
    []
  end

  def self.compatible(packs, title_id)
    id = title_id.to_s.downcase
    return [] if id.empty?

    packs.select { |pack| pack["title_ids"].include?(id) }
  end

  def self.game?(asset)
    asset.game? && asset.ready? && asset.metadata["platform"] == "wiiu" &&
      asset.metadata["format"] == "wua" && asset.metadata["title_id"].to_s.match?(/\A00050000\h{8}\z/i)
  end

  # Settings that help a weak integrated GPU, as { category => preset }, or nil: Resolution packs
  # at 960x540 (the kiosk shows the TV picture at 1080x608) and Shadow packs at their Low preset.
  # FPS packs are never suggested: they need about twice the GPU time per second.
  def self.suggested(pack)
    pattern = case pack["name"]
    when /shadow/i then /\blow\b/i
    when /resolution/i then /\A960x540\b/
    end
    return if pattern.nil?

    choice = pack["categories"].each_with_object({}) do |category, presets|
      preset = category["presets"].find { |name| name.match?(pattern) }
      presets[category["name"]] = preset if preset
    end
    choice.presence
  end

  # metadata.graphic_packs from the account page form. `params` is
  # { "<n>" => { "enabled" => "1", "path" => pack path, "presets" => { "<category index>" => preset } } }.
  # Only compatible packs and their own presets are kept; a category left at its default is left out.
  def self.selection_from(packs, params)
    by_path = packs.index_by { |pack| pack["path"] }
    rows = params.is_a?(ActionController::Parameters) ? params.to_unsafe_h : {}
    rows.values.filter_map do |row|
      next unless row.is_a?(Hash)

      pack = by_path[row["path"].to_s]
      next unless pack && row["enabled"] == "1"

      chosen = row["presets"].is_a?(Hash) ? row["presets"] : {}
      presets = pack["categories"].each_with_index.each_with_object({}) do |(category, index), result|
        preset = chosen[index.to_s].to_s
        result[category["name"]] = preset if category["presets"].include?(preset) && preset != category["default"]
      end
      { "path" => pack["path"], "presets" => presets }
    end.uniq { |entry| entry["path"] }.first(MAX_SELECTED)
  end
end
