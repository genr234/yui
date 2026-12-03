require "cgi"
require "digest"
require "net/http"

module DolphinPatch
  RUNTIME = "dolphin-patch"
  GAME_ID = /\A[A-Z0-9]{6}\z/
  FILE_NAME = /\A([A-Z0-9]{6})(?:-[\w -]+)?\.ini\z/i
  MAX_BYTES = 64.kilobytes
  MAX_REMOTE_BYTES = 2.megabytes
  MAX_DISCOVERED = 250
  MAX_SELECTED = 32
  TIMEOUT = 10 # seconds, per request

  HEX_PAIR = /\A\h{8}[ \t]+\h{8}\z/
  PLACEHOLDER_PAIR = /\A[0-9A-Fa-fXxYyZz?]{8}[ \t]+[0-9A-Fa-fXxYyZz?]{8}(?:\s|$)/

  ENHANCEMENT_KEYWORDS = /\b(60\s*fps|30\s*fps|fps|framerate|frame\s*rate|widescreen|16:9|4:3|aspect\s*ratio|deflicker|no\s*bloom|disable\s*bloom|remove\s*bloom|bloom|no\s*blur|disable\s*blur|dof|depth\s*of\s*field|no\s*hud|hide\s*hud|fov|camera\s*distance|progressive|480p|draw\s*distance|skip\s*intro|unlock\s*everything|classic\s*controller|pro\s*controller|no\s*waggle)\b/i

  REGION_FAMILIES = {
    "E" => :ntsc_u, "N" => :ntsc_u,
    "J" => :ntsc_j,
    "K" => :ntsc_k, "Q" => :ntsc_k, "T" => :ntsc_k,
    "P" => :pal, "D" => :pal, "F" => :pal, "I" => :pal, "S" => :pal,
    "H" => :pal, "X" => :pal, "Y" => :pal, "Z" => :pal, "L" => :pal,
    "M" => :pal, "V" => :pal, "U" => :pal
  }.freeze

  SOURCE_LABELS = {
    "dolphin" => "Dolphin",
    "wiki" => "Dolphin Wiki",
    "geckocodes" => "GeckoCodes"
  }.freeze

  LOSSLESS_FRAME_GENS = %w[LSFG3 LSFG2 Off].freeze
  LOSSLESS_SCALING_TYPES = %w[Off LS1 FSR NIS SGSR BicubicCAS Anime4K XBR SharpBilinear Integer Nearest].freeze
  LOSSLESS_CAPTURE_APIS = %w[WGC DXGI].freeze

  # Callable(URI) -> response body String or nil. Replaced in tests so nothing hits the network.
  mattr_accessor :downloader, default: ->(uri) { DolphinPatch.http_get(uri) }

  def self.game?(asset)
    asset.game? && asset.ready? && %w[wii gamecube].include?(asset.metadata["platform"]) && GAME_ID.match?(asset.game_id.to_s)
  end

  def self.compatible(assets, game)
    assets.select do |asset|
      asset.ready? && asset.kind == "runtime" && asset.metadata["runtime"] == RUNTIME && asset.metadata["game_id"] == game.game_id
    end
  end

  def self.cache_path(game_id)
    id = game_id.to_s.upcase
    AssetStorage.dolphin_patches_dir.join("#{id}.json") if GAME_ID.match?(id)
  end

  def self.cached?(game_id)
    path = cache_path(game_id)
    path.present? && path.file?
  end

  # Returns nil when patches have not been discovered for game_id yet, or an Array of patch hashes.
  def self.read_cache(game_id)
    path = cache_path(game_id)
    return nil unless path&.file?

    parsed = JSON.parse(File.read(path))
    parsed.is_a?(Hash) && parsed["patches"].is_a?(Array) ? parsed["patches"] : []
  rescue SystemCallError, JSON::ParserError
    nil
  end

  # Auto-discovers Gecko patches for a 6-character Wii/GameCube disc ID from:
  #   1. Dolphin's official Data/Sys/GameSettings/<GAME_ID>.ini
  #   2. Dolphin Wiki's Enhancements / Gecko sections (region-matched)
  #   3. The WiiRD / GeckoCodes database (codes.rc24.xyz, Dolphin's built-in DownloadCodes source)
  # Results are cached at storage/dolphin_patches/<GAME_ID>.json.
  def self.discover(game_id, force: false)
    id = game_id.to_s.upcase
    return [] unless GAME_ID.match?(id)

    if !force && (existing = read_cache(id))
      return existing
    end

    collected = []
    collected.concat(fetch_dolphin_ini(id))
    collected.concat(fetch_dolphin_wiki(id))
    collected.concat(fetch_geckocodes(id))

    patches = deduplicate_and_rank(collected)
    write_cache(id, patches)
    patches
  end

  def self.write_cache(game_id, patches)
    path = cache_path(game_id)
    return unless path

    FileUtils.mkdir_p(path.dirname)
    temp = path.sub_ext(".json.#{SecureRandom.hex(4)}.tmp")
    payload = {
      "game_id" => game_id,
      "fetched_at" => Time.current.utc.iso8601,
      "patches" => patches
    }
    File.write(temp, JSON.generate(payload))
    File.rename(temp, path)
  end

  # Copy only Gecko definitions and their selected names, never emulator settings.
  def self.read(path)
    text = File.binread(path, MAX_BYTES + 1).force_encoding(Encoding::UTF_8)
    return if text.bytesize > MAX_BYTES || !text.valid_encoding?

    sections = Hash.new { |hash, key| hash[key] = [] }
    section = nil
    text.delete_prefix("\uFEFF").each_line do |line|
      line = line.strip
      if line.start_with?("[")
        section = line
        sections[section] if section == "[Gecko_Enabled]"
      elsif %w[[Gecko] [Gecko_Enabled] [Gecko_Disabled]].include?(section)
        line = line.delete_prefix("+") if section == "[Gecko]"
        if line.match?(/\A\$[^\x00-\x1f{}]+\z/) || (section == "[Gecko]" && line.match?(HEX_PAIR))
          sections[section] << line
        end
      end
    end
    definitions = sections["[Gecko]"]
    return unless definitions.first&.start_with?("$") && definitions.any? { |line| !line.start_with?("$") }

    # Dolphin removes the optional [author] suffix from definition names.
    names = definitions.grep(/\A\$/).map { |line| line.split("[", 2).first.rstrip }
    enabled = sections.key?("[Gecko_Enabled]") ? sections["[Gecko_Enabled]"] & names : names
    enabled -= sections["[Gecko_Disabled]"]
    return if enabled.empty?

    ([ "[Gecko]", *definitions, "", "[Gecko_Enabled]", *enabled ]).join("\n") + "\n"
  end

  # Builds a combined sanitized Gecko GameINI from selected discovered patches
  # and/or a pre-sanitized custom GameINI string. Returns nil when nothing is enabled.
  def self.build_ini(selected_patches, custom_ini: nil)
    definitions = []
    enabled = []
    used_names = {}

    if custom_ini.present?
      parse_sanitized_ini(custom_ini).each do |entry|
        key = entry[:enabled_name].downcase
        next if used_names[key]

        used_names[key] = true
        definitions << entry[:header]
        definitions.concat(entry[:lines])
        enabled << entry[:enabled_name] if entry[:enabled]
      end
    end

    Array(selected_patches).first(MAX_SELECTED).each do |patch|
      lines = Array(patch["lines"]).map(&:to_s).select { |line| line.match?(HEX_PAIR) }
      next if lines.empty?

      base_name = sanitize_code_name(patch["name"].to_s)
      next if base_name.empty?

      unique = base_name
      suffix = 2
      while used_names[unique.downcase]
        unique = "#{base_name} (#{suffix})"
        suffix += 1
      end
      used_names[unique.downcase] = true

      author = sanitize_code_name(patch["author"].to_s)
      header = author.empty? ? "$#{unique}" : "$#{unique} [#{author}]"
      definitions << header
      definitions.concat(lines)
      enabled << "$#{unique}"
    end

    return nil if enabled.empty?

    ([ "[Gecko]", *definitions, "", "[Gecko_Enabled]", *enabled ]).join("\n") + "\n"
  end

  def self.sanitize_lossless_profile(params)
    raw = params.is_a?(ActionController::Parameters) ? params.to_unsafe_h : (params.is_a?(Hash) ? params : {})
    fg = raw["frame_generation"].to_s
    fg = "LSFG3" unless LOSSLESS_FRAME_GENS.include?(fg)
    mult = raw["multiplier"].to_i
    mult = 2 unless mult.between?(2, 4)
    perf = raw.key?("performance_mode") ? raw["performance_mode"].to_s == "1" : true
    flow = raw["flow_scale"].to_i
    flow = 75 unless flow.between?(25, 100)
    scaling = raw["scaling_type"].to_s
    scaling = "Off" unless LOSSLESS_SCALING_TYPES.include?(scaling)
    capture = raw["capture_api"].to_s
    capture = "WGC" unless LOSSLESS_CAPTURE_APIS.include?(capture)
    delay = raw.key?("auto_scale_delay") && raw["auto_scale_delay"].to_s != "" ? raw["auto_scale_delay"].to_i.clamp(0, 30) : 3
    draw_fps = raw["draw_fps"].to_s == "1"

    {
      "frame_generation" => fg,
      "multiplier" => mult,
      "performance_mode" => perf,
      "flow_scale" => flow,
      "scaling_type" => scaling,
      "capture_api" => capture,
      "auto_scale_delay" => delay,
      "draw_fps" => draw_fps
    }
  end

  # Parses [Gecko] entries out of a Dolphin GameSettings INI string.
  def self.parse_ini_codes(text, source: "dolphin", default_category: "enhancement")
    return [] if text.blank?

    codes = []
    in_gecko = false
    current = nil
    invalid = false

    flush = lambda do
      if current && !invalid && current[:lines].any?
        codes << finalize_patch(current, source: source, default_category: default_category)
      end
      current = nil
      invalid = false
    end

    text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("").delete_prefix("\uFEFF").each_line do |raw|
      line = raw.strip
      if line.start_with?("[")
        flush.call
        in_gecko = line.casecmp?("[Gecko]")
        next
      end
      next unless in_gecko
      next if line.empty? || line.start_with?("#")

      line = line.delete_prefix("+")
      if line.start_with?("$")
        flush.call
        name, author = split_name_author(line.delete_prefix("$"))
        current = { name: name, author: author, lines: [], notes: [], revision: extract_revision(line) }
      elsif current
        if line.start_with?("*")
          note = line.delete_prefix("*").strip
          current[:notes] << note unless note.empty?
        elsif line.match?(HEX_PAIR)
          current[:lines] << normalize_hex_pair(line)
        elsif line.match?(PLACEHOLDER_PAIR)
          invalid = true
        end
      end
    end
    flush.call
    codes.compact
  end

  # Parses Gecko codes from Dolphin Wiki wikitext, keeping only blocks whose
  # region matches game_id (or that are explicitly region-free / F6 pattern codes)
  # and skipping Action Replay blocks.
  def self.parse_wiki_page(wikitext, game_id)
    return [] if wikitext.blank? || !GAME_ID.match?(game_id.to_s)

    target_region = REGION_FAMILIES[game_id[3]]
    headings = {}
    prose_since_heading = +""
    codes = []

    scanner = wikitext.to_s.dup.force_encoding(Encoding::UTF_8).scrub("")
    pos = 0
    pattern = /(^[=]{2,5}[^=\n]+[=]{2,5}[ \t]*$|<pre\b[^>]*>.*?<\/pre>)/mi

    while (match = pattern.match(scanner, pos))
      prose_since_heading << scanner[pos...match.begin(0)]
      token = match[0]
      pos = match.end(0)

      if token.start_with?("=")
        level = token[/\A=+/].length
        title = clean_wiki_text(token.gsub(/\A=+|=+\z/, ""))
        headings[level] = title
        headings.delete_if { |k, _| k > level }
        prose_since_heading = +""
        next
      end

      top_section = headings[2].to_s
      next if top_section.match?(/\A(Testing|Version Compatibility|Configuration)\z/i)

      context_headings = headings.keys.sort.map { |k| headings[k] }.join(" / ")
      # Never misclassify an Action Replay block as a Gecko code.
      if (prose_since_heading.match?(/action\s*replay/i) || context_headings.match?(/action\s*replay/i)) &&
         !prose_since_heading.match?(/gecko/i) && !context_headings.match?(/gecko/i)
        prose_since_heading = +""
        next
      end

      body = token.sub(/\A<pre\b[^>]*>/i, "").sub(/<\/pre>\z/i, "")
      parsed = parse_wiki_pre_block(body, headings: headings, game_id: game_id, target_region: target_region, prose: prose_since_heading)
      codes.concat(parsed)
      prose_since_heading = +""
    end

    codes
  end

  # Parses the WiiRD / GeckoCodes text format (Dolphin Source/Core/Core/GeckoCodeConfig.cpp).
  def self.parse_geckocodes_txt(text, game_id)
    return [] if text.blank?

    lines = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("").delete_prefix("\uFEFF").lines
    return [] if lines.length < 4
    return [] unless lines[0].strip.casecmp?(game_id.to_s)

    codes = []
    current = nil
    state = :header # :header -> :code -> :notes
    invalid = false

    flush = lambda do
      if current && !invalid && current[:lines].any?
        category = current[:name].match?(ENHANCEMENT_KEYWORDS) ? "enhancement" : "cheat"
        codes << finalize_patch(current, source: "geckocodes", default_category: category)
      end
      current = nil
      state = :header
      invalid = false
    end

    lines.drop(3).each do |raw|
      line = CGI.unescapeHTML(raw.strip)
      if line.empty?
        flush.call
        next
      end

      case state
      when :header
        name, author = split_name_author(line.delete_prefix("$"))
        current = { name: name, author: author, lines: [], notes: [], revision: extract_revision(line) }
        state = :code
      when :code
        if line.match?(HEX_PAIR)
          current[:lines] << normalize_hex_pair(line)
        elsif line.match?(PLACEHOLDER_PAIR)
          invalid = true
        else
          current[:notes] << line
          state = :notes
        end
      when :notes
        if line.match?(PLACEHOLDER_PAIR)
          invalid = true
        else
          current[:notes] << line
        end
      end
    end
    flush.call
    codes.compact
  end

  def self.fetch_dolphin_ini(game_id)
    uri = URI("https://raw.githubusercontent.com/dolphin-emu/dolphin/master/Data/Sys/GameSettings/#{game_id}.ini")
    body = safe_download(uri)
    parse_ini_codes(body, source: "dolphin", default_category: "enhancement")
  end

  def self.fetch_dolphin_wiki(game_id)
    uri = URI("https://wiki.dolphin-emu.org/api.php?action=query&titles=#{game_id}&redirects=1&prop=revisions&rvprop=content&rvslots=main&format=json")
    body = safe_download(uri)
    return [] if body.blank?

    data = JSON.parse(body)
    pages = data.dig("query", "pages")
    return [] unless pages.is_a?(Hash)

    pages.values.flat_map do |page|
      content = page.dig("revisions", 0, "slots", "main", "*")
      parse_wiki_page(content, game_id)
    end
  rescue JSON::ParserError
    []
  end

  def self.fetch_geckocodes(game_id)
    uri = URI("https://codes.rc24.xyz/txt.php?txt=#{game_id}")
    body = safe_download(uri)
    parse_geckocodes_txt(body, game_id)
  end

  def self.safe_download(uri)
    downloader.call(uri)
  rescue StandardError => error
    Rails.logger.info("[DolphinPatch] #{uri}: #{error.class}: #{error.message}")
    nil
  end

  def self.http_get(uri, redirects = 3)
    return nil if redirects < 0

    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
      open_timeout: TIMEOUT, read_timeout: TIMEOUT, write_timeout: TIMEOUT, ssl_timeout: TIMEOUT) do |http|
      request = Net::HTTP::Get.new(uri)
      request["User-Agent"] = "Yui-Arcade/1.0"
      response = http.request(request)
      if response.is_a?(Net::HTTPRedirection) && response["location"].present?
        target = URI.join(uri, response["location"])
        return nil unless target.scheme == "https" && target.host == uri.host

        return http_get(target, redirects - 1)
      end
      return nil unless response.is_a?(Net::HTTPOK)
      return nil if response.content_length.to_i > MAX_REMOTE_BYTES

      body = response.body
      body && body.bytesize <= MAX_REMOTE_BYTES ? body : nil
    end
  end

  class << self
    private

    def parse_sanitized_ini(text)
      sections = Hash.new { |h, k| h[k] = [] }
      section = nil
      text.each_line do |raw|
        line = raw.strip
        if line.start_with?("[")
          section = line
        elsif %w[[Gecko] [Gecko_Enabled]].include?(section) && !line.empty?
          sections[section] << line
        end
      end
      enabled_set = sections["[Gecko_Enabled]"].each_with_object({}) { |n, h| h[n] = true }
      entries = []
      current = nil
      sections["[Gecko]"].each do |line|
        if line.start_with?("$")
          entries << current if current && current[:lines].any?
          enabled_name = line.split("[", 2).first.rstrip
          current = { header: line, enabled_name: enabled_name, lines: [], enabled: enabled_set.key?(enabled_name) }
        elsif current && line.match?(HEX_PAIR)
          current[:lines] << normalize_hex_pair(line)
        end
      end
      entries << current if current && current[:lines].any?
      entries
    end

    def parse_wiki_pre_block(body, headings:, game_id:, target_region:, prose:)
      raw_lines = body.lines.map { |l| CGI.unescapeHTML(l.strip) }
      chunks = []
      current = nil
      invalid = false

      flush = lambda do
        if current && !invalid && current[:lines].any?
          chunks << current
        end
        current = nil
        invalid = false
      end

      raw_lines.each do |line|
        next if line.empty? || line.start_with?("#") || line.casecmp?("[Gecko]")

        if line.start_with?("$")
          flush.call
          name, author = split_name_author(line.delete_prefix("$"))
          current = { name: name, author: author, lines: [], notes: [], raw_title: line, has_dollar: true }
        elsif line.match?(HEX_PAIR)
          current ||= { name: headings[3].presence || headings[4].presence || "Enhancement", author: "", lines: [], notes: [], raw_title: "", has_dollar: false }
          current[:lines] << normalize_hex_pair(line)
        elsif line.match?(PLACEHOLDER_PAIR)
          invalid = true
        elsif current.nil?
          name, author = split_name_author(line)
          current = { name: name, author: author, lines: [], notes: [], raw_title: line, has_dollar: false }
        elsif line.start_with?("*")
          note = line.delete_prefix("*").strip
          current[:notes] << note unless note.empty?
        end
      end
      flush.call

      heading_chain = headings.keys.sort.map { |k| headings[k] }.join(" ")
      section_note = clean_wiki_text(prose.lines.last(3).join(" ")).truncate(220)

      chunks.filter_map do |chunk|
        # Require either a `$` header or explicit Gecko wording on the page so
        # non-Gecko hex tables aren't mistaken for Gecko codes.
        next unless chunk[:has_dollar] || heading_chain.match?(/gecko/i) || prose.match?(/gecko/i)

        label_text = [ heading_chain, chunk[:raw_title] ].join(" ")
        next unless wiki_region_matches?(label_text, chunk[:lines], game_id, target_region)

        # If the block had only a generic heading title, enrich with the parent heading.
        if chunk[:name].match?(/\A(NTSC-[UJK]|PAL|USA|Europe|Japan|Korea)\b/i) && headings[3].present?
          chunk[:name] = headings[3]
        end
        chunk[:notes] << section_note if chunk[:notes].empty? && section_note.present?
        chunk[:revision] = extract_revision(label_text)
        finalize_patch(chunk, source: "wiki", default_category: "enhancement")
      end
    end

    def wiki_region_matches?(label_text, lines, game_id, target_region)
      # Explicit 6-char Game ID mentioned: must match exactly.
      explicit_ids = label_text.scan(/\b[A-Z0-9]{6}\b/).select { |tok| tok.match?(/\A[GRSD][A-Z0-9]{2}[A-Z][A-Z0-9]{2}\z/) }
      return explicit_ids.include?(game_id) if explicit_ids.any?

      detected = detect_regions(label_text)
      if detected.any?
        return target_region.present? && detected.include?(target_region)
      end

      return true if label_text.match?(/\b(all\s*regions?|region[\s-]*free|universal)\b/i)
      # F6 Gecko opcode searches RAM by pattern and works across regions.
      lines.first.to_s.start_with?("F6")
    end

    def detect_regions(text)
      regions = []
      regions << :ntsc_u if text.match?(/\b(ntsc[\s-]*u|usa|north\s*america)\b/i)
      regions << :pal if text.match?(/\b(pal|europe|eur|australia)\b/i)
      regions << :ntsc_j if text.match?(/\b(ntsc[\s-]*j|japan|jpn)\b/i)
      regions << :ntsc_k if text.match?(/\b(ntsc[\s-]*k|korea|kor)\b/i)
      regions
    end

    def extract_revision(text)
      match = text.to_s.match(/\brev(?:ision)?\.?\s*(\d+)\b/i) || text.to_s.match(/\bv1\.0(\d)\b/i)
      match ? match[1].to_i : nil
    end

    def split_name_author(raw)
      if (match = raw.to_s.match(/\A(.*?)\s*\[([^\[\]]+)\]\s*\z/))
        [ match[1].strip, match[2].strip ]
      else
        [ raw.to_s.strip, "" ]
      end
    end

    def sanitize_code_name(name)
      name.to_s.gsub(/[\x00-\x1f{}\[\]]+/, " ").gsub(/\s+/, " ").strip.truncate(140)
    end

    def normalize_hex_pair(line)
      parts = line.strip.split(/[ \t]+/, 2)
      "#{parts[0].upcase} #{parts[1].upcase}"
    end

    def clean_wiki_text(text)
      text.to_s
        .gsub(/<!--.*?-->/m, " ")
        .gsub(/\{\{[^}]*\}\}/, " ")
        .gsub(/\[\[(?:[^\]|]*\|)?([^\]]+)\]\]/, '\1')
        .gsub(/\[https?:\/\/\S+\s+([^\]]+)\]/, '\1')
        .gsub(/<[^>]+>/, " ")
        .gsub(/''+/, "")
        .gsub(/\s+/, " ")
        .strip
    end

    def finalize_patch(raw, source:, default_category:)
      name = sanitize_code_name(raw[:name])
      lines = Array(raw[:lines]).select { |l| l.match?(HEX_PAIR) }
      return nil if name.empty? || lines.empty?

      author = sanitize_code_name(raw[:author])
      notes = Array(raw[:notes]).map { |n| n.to_s.gsub(/\s+/, " ").strip }.reject(&:empty?).join(" ").truncate(240)
      id = Digest::SHA256.hexdigest(lines.join("\n"))[0, 12]
      patch = {
        "id" => id,
        "name" => name,
        "author" => author.presence,
        "source" => source,
        "category" => default_category,
        "notes" => notes.presence,
        "lines" => lines
      }
      patch["revision"] = raw[:revision] unless raw[:revision].nil?
      patch.compact
    end

    def deduplicate_and_rank(patches)
      source_rank = { "dolphin" => 0, "wiki" => 1, "geckocodes" => 2 }
      by_id = {}
      patches.each do |patch|
        existing = by_id[patch["id"]]
        if existing.nil? || source_rank.fetch(patch["source"], 9) < source_rank.fetch(existing["source"], 9)
          by_id[patch["id"]] = patch
        end
      end

      enhancements, cheats = by_id.values.partition { |p| p["category"] == "enhancement" }
      enhancements.sort_by! { |p| [ source_rank.fetch(p["source"], 9), p["name"].downcase ] }
      cheats.sort_by! { |p| p["name"].downcase }
      (enhancements + cheats).first(MAX_DISCOVERED)
    end
  end
end
