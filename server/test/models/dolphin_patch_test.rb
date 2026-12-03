require "test_helper"

class DolphinPatchTest < ActiveSupport::TestCase
  test "parses Dolphin GameSettings Gecko codes and ignores other sections or placeholders" do
    ini = <<~INI
      # RMCE01 - Mario Kart Wii
      [ActionReplay]
      $Ignored AR
      04000000 00000001
      [Gecko]
      $Force 30 FPS [Nick Reynolds]
      *Limits the frame rate to 30 FPS.
      004250d4 00000002
      0029fd69 00000002
      $Broken Placeholder [Someone]
      2834XXXX YYYYZZZZ
      04000000 00000001
    INI

    codes = DolphinPatch.parse_ini_codes(ini, source: "dolphin")
    assert_equal 1, codes.size
    code = codes.first
    assert_equal "Force 30 FPS", code["name"]
    assert_equal "Nick Reynolds", code["author"]
    assert_equal "dolphin", code["source"]
    assert_equal "enhancement", code["category"]
    assert_equal "Limits the frame rate to 30 FPS.", code["notes"]
    assert_equal [ "004250D4 00000002", "0029FD69 00000002" ], code["lines"]
  end

  test "parses Dolphin Wiki enhancements with strict region matching and skips Action Replay" do
    wiki = <<~WIKI
      == Enhancements ==
      === 60 FPS in Multiplayer ===
      Makes split-screen run at 60 FPS.

      ==== NTSC-U ====
      <pre>
      $60FPS in Multiplayer [Nick Reynolds]
      004250D4 00000001
      0029FD69 00000000
      </pre>

      ==== PAL ====
      <pre>
      $60FPS in Multiplayer PAL [Nick Reynolds]
      00429454 00000001
      002A40E9 00000000
      </pre>

      ==== NTSC-U Rev 1 ====
      <pre>
      $60FPS Rev 1 [Nick Reynolds]
      004250D4 00000003
      </pre>

      === Bloom ===
      To disable bloom completely, use the Action Replay code below.
      <pre>
      No Bloom Effects
      0400EDB8 4E800020
      </pre>

      === Widescreen ===
      Region-free Gecko pattern code.
      <pre>
      $16:9 Widescreen
      F6000001 80008180
      90850420 C0030000
      </pre>
    WIKI

    ntsc = DolphinPatch.parse_wiki_page(wiki, "RMCE01")
    assert_equal [ "60FPS in Multiplayer", "60FPS Rev 1", "16:9 Widescreen" ], ntsc.map { |c| c["name"] }
    assert_equal 1, ntsc.find { |c| c["name"] == "60FPS Rev 1" }["revision"]

    pal = DolphinPatch.parse_wiki_page(wiki, "RMCP01")
    assert_equal [ "60FPS in Multiplayer PAL", "16:9 Widescreen" ], pal.map { |c| c["name"] }
  end

  test "parses WiiRD GeckoCodes text, rejects placeholder codes, and classifies enhancements" do
    txt = <<~TXT
      RMCE01
      Mario Kart Wii

      No HUD [Anarion]
      0452FDBC 60000000
      Hides the race HUD.

      Everlasting Items v1 [Anarion]
      046FE200 80040078
      2834XXXX YYYYZZZZ
      Fill in button activator placeholders.

      Infinite Mushrooms [Tester]
      04001234 00000063
      Always &lt;3 mushrooms.
    TXT

    codes = DolphinPatch.parse_geckocodes_txt(txt, "RMCE01")
    assert_equal 2, codes.size
    hud = codes.find { |c| c["name"] == "No HUD" }
    cheat = codes.find { |c| c["name"] == "Infinite Mushrooms" }
    assert_equal "enhancement", hud["category"]
    assert_equal "cheat", cheat["category"]
    assert_equal "Always <3 mushrooms.", cheat["notes"]
  end

  test "discover merges sources, deduplicates preferring official Dolphin, and caches on disk" do
    DolphinPatch.downloader = lambda do |uri|
      case uri.host
      when "raw.githubusercontent.com"
        "[Gecko]\n$Force 30 FPS [Nick Reynolds]\n004250D4 00000002\n"
      when "wiki.dolphin-emu.org"
        JSON.generate(query: { pages: { "1" => { revisions: [ { slots: { main: { "*" => "== Enhancements ==\n=== 60 FPS ===\n==== NTSC-U ====\n<pre>\n$60FPS [Nick]\n004250D4 00000001\n</pre>\n" } } } ] } } })
      when "codes.rc24.xyz"
        "RMCE01\nMario Kart Wii\n\nDuplicate 30 FPS [Mirror]\n004250D4 00000002\n\nInfinite Items [Foo]\n04000001 00000001\n"
      end
    end

    patches = DolphinPatch.discover("RMCE01")
    assert DolphinPatch.cached?("RMCE01")
    assert_equal [ "Force 30 FPS", "60FPS", "Infinite Items" ], patches.map { |p| p["name"] }
    assert_equal "dolphin", patches.first["source"]

    # Subsequent read uses the cache without hitting downloader.
    DolphinPatch.downloader = ->(_uri) { raise "should not download when cached" }
    assert_equal patches, DolphinPatch.discover("RMCE01")
  end

  test "build_ini combines discovered patches and custom INI safely" do
    custom = "[Gecko]\n$Custom Code\n04000000 00000001\n\n[Gecko_Enabled]\n$Custom Code\n"
    selected = [
      { "name" => "60 FPS", "author" => "Nick", "lines" => [ "004250D4 00000001" ] },
      { "name" => "60 FPS", "author" => "Other", "lines" => [ "004250D4 00000002" ] }
    ]

    ini = DolphinPatch.build_ini(selected, custom_ini: custom)
    assert_includes ini, "$Custom Code\n04000000 00000001"
    assert_includes ini, "$60 FPS [Nick]\n004250D4 00000001"
    assert_includes ini, "$60 FPS (2) [Other]\n004250D4 00000002"
    assert_includes ini, "[Gecko_Enabled]\n$Custom Code\n$60 FPS\n$60 FPS (2)\n"
  end

  test "sanitize_lossless_profile applies kiosk-safe defaults and clamps out-of-range values" do
    profile = DolphinPatch.sanitize_lossless_profile(
      "frame_generation" => "Invalid",
      "multiplier" => "99",
      "performance_mode" => "0",
      "flow_scale" => "10",
      "scaling_type" => "LS1",
      "capture_api" => "Bogus",
      "auto_scale_delay" => "99",
      "draw_fps" => "1"
    )
    assert_equal({
      "frame_generation" => "LSFG3",
      "multiplier" => 2,
      "performance_mode" => false,
      "flow_scale" => 75,
      "scaling_type" => "LS1",
      "capture_api" => "WGC",
      "auto_scale_delay" => 30,
      "draw_fps" => true
    }, profile)
  end
end
