module DolphinPatch
  RUNTIME = "dolphin-patch"
  GAME_ID = /\A[A-Z0-9]{6}\z/
  FILE_NAME = /\A([A-Z0-9]{6})(?:-[\w -]+)?\.ini\z/i
  MAX_BYTES = 64.kilobytes

  def self.game?(asset)
    asset.game? && asset.ready? && %w[wii gamecube].include?(asset.metadata["platform"]) && GAME_ID.match?(asset.game_id.to_s)
  end

  def self.compatible(assets, game)
    assets.select do |asset|
      asset.ready? && asset.kind == "runtime" && asset.metadata["runtime"] == RUNTIME && asset.metadata["game_id"] == game.game_id
    end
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
        if line.match?(/\A\$[^\x00-\x1f{}]+\z/) || (section == "[Gecko]" && line.match?(/\A\h{8}[ \t]+\h{8}\z/))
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
end
