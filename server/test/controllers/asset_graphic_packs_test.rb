require "test_helper"
require_relative "../support/wiiu_fixtures"

class AssetGraphicPacksTest < ActionDispatch::IntegrationTest
  include WiiuFixtures

  test "matches a Dolphin patch by disc and stores graphics options independently" do
    sign_in_with_passkey
    account = Account.create!(name: "Arcade")
    game = account.assets.create!(kind: "game", title: "Wii game", filename: "Wii game.rvz", byte_size: 1,
      status: "ready", metadata: { "platform" => "wii", "game_id" => "RMCE01" })
    code = "[Gecko]\n$FPS [Author]\n04000000 00000000\n"
    body = "[Core]\nCPUThread = True\n#{code}[Gecko_Enabled]\n$FPS\n"
    patch_asset = account.assets.create!(kind: "runtime", title: "Wii patch", filename: "RMCE01.ini", byte_size: body.bytesize, status: "processing")
    FileUtils.mkdir_p(patch_asset.directory)
    File.binwrite(patch_asset.file_path, body)
    ProcessAssetJob.perform_now(patch_asset.id)
    assert patch_asset.reload.ready?, patch_asset.error

    get account_assets_path(account)
    assert_select "option[value='#{patch_asset.id}']", text: "Wii patch"
    path = graphic_packs_account_asset_path(account, game)
    patch path, params: { patch_id: patch_asset.id }
    assert_response :see_other
    assert_equal "#{code}\n[Gecko_Enabled]\n$FPS\n", game.reload.metadata["dolphin_patch_ini"]

    scaler = account.assets.create!(kind: "runtime", title: "Lossless Scaling", filename: "LS.zip", byte_size: 1,
      status: "ready", metadata: { "runtime" => "lossless-scaling" })
    patch path, params: {
      spatial_upscaling: "1",
      lossless_scaling: scaler.id,
      lossless_scaling_setup: "1",
      show_performance: "1",
      lossless_scaling_profile: {
        frame_generation: "LSFG3",
        multiplier: "2",
        performance_mode: "1",
        flow_scale: "75",
        scaling_type: "Off",
        capture_api: "WGC",
        auto_scale_delay: "4",
        draw_fps: "1"
      }
    }
    assert_response :see_other
    assert_equal scaler.id.to_s, game.reload.metadata["lossless_scaling"]
    assert_equal true, game.metadata["spatial_upscaling"]
    assert_equal true, game.metadata["lossless_scaling_setup"]
    assert_equal true, game.metadata["show_performance"]
    assert_equal({
      "frame_generation" => "LSFG3",
      "multiplier" => 2,
      "performance_mode" => true,
      "flow_scale" => 75,
      "scaling_type" => "Off",
      "capture_api" => "WGC",
      "auto_scale_delay" => 4,
      "draw_fps" => true
    }, game.metadata["lossless_scaling_profile"])
    assert_equal patch_asset.id.to_s, game.metadata["dolphin_patch_id"]

    patch path, params: { patch_id: scaler.id }
    assert_equal patch_asset.id.to_s, game.reload.metadata["dolphin_patch_id"]
    patch path, params: { patch_id: "" }
    assert_response :see_other
    assert_nil game.reload.metadata["dolphin_patch_ini"]
    assert_equal scaler.id.to_s, game.metadata["lossless_scaling"]
    patch path, params: { spatial_upscaling: "0", lossless_scaling: "", lossless_scaling_setup: "1", show_performance: "1" }
    assert_nil game.reload.metadata["lossless_scaling_setup"]
    assert_nil game.metadata["lossless_scaling_profile"]
    assert_equal true, game.metadata["show_performance"], "FPS must be available for a baseline without the helper"
  end

  test "auto-discovers Wii patches and applies selected discovered Gecko codes" do
    sign_in_with_passkey
    account = Account.create!(name: "Arcade")
    game = account.assets.create!(kind: "game", title: "Mario Kart Wii", filename: "MKW.rvz", byte_size: 1,
      status: "ready", metadata: { "platform" => "wii", "game_id" => "RMCE01", "revision" => 0 })
    DolphinPatch.downloader = lambda do |uri|
      if uri.host == "raw.githubusercontent.com"
        "[Gecko]\n$Force 30 FPS [Nick]\n004250D4 00000002\n"
      end
    end

    post discover_patches_account_asset_path(account, game)
    assert_response :see_other
    cached = DolphinPatch.read_cache("RMCE01")
    assert_equal 1, cached.size

    get account_assets_path(account)
    assert_response :success
    assert_select "strong", text: "Force 30 FPS"

    patch graphic_packs_account_asset_path(account, game), params: { discovered_patches: [ cached.first["id"] ] }
    assert_response :see_other
    assert_equal [ cached.first["id"] ], game.reload.metadata["dolphin_patches"]
    assert_includes game.metadata["dolphin_patch_ini"], "$Force 30 FPS [Nick]\n004250D4 00000002"
    assert_includes game.metadata["dolphin_patch_ini"], "[Gecko_Enabled]\n$Force 30 FPS\n"
  end

  test "saves show_performance toggle on retro games too" do
    sign_in_with_passkey
    account = Account.create!(name: "Arcade")
    retro = account.assets.create!(kind: "game", title: "Super Metroid", filename: "metroid.sfc", byte_size: 1,
      status: "ready", metadata: { "platform" => "snes" })

    patch graphic_packs_account_asset_path(account, retro), params: { show_performance: "1" }
    assert_response :see_other
    assert_equal true, retro.reload.metadata["show_performance"]

    patch graphic_packs_account_asset_path(account, retro), params: { show_performance: "0" }
    assert_response :see_other
    assert_equal false, retro.reload.metadata["show_performance"]
  end

  test "matches uploaded packs by title ID and syncs only the selected pack and preset" do
    sign_in_with_passkey
    account = Account.create!(name: "Arcade")
    catalog = account.assets.create!(kind: "runtime", title: "Graphic packs", filename: "graphicPacks991.zip", byte_size: 0,
      status: "processing", metadata: { "archive" => "zip" })
    FileUtils.mkdir_p(catalog.directory)
    Zip::File.open(catalog.file_path.to_s, create: true) do |zip|
      { "Resolution" => "0005000010102000", "Unrelated" => "0005000010102100" }.each do |name, title_id|
        zip.get_output_stream("NintendoLand/#{name}/rules.txt") do |stream|
          stream.write("[Definition]\ntitleIds = #{title_id}\nname = #{name}\nversion = 4\n[Preset]\nname = 1280x720\n[Preset]\nname = 960x540\n")
        end
      end
    end
    catalog.update!(byte_size: catalog.file_path.size)
    ProcessAssetJob.perform_now(catalog.id)
    assert catalog.reload.ready?, catalog.error
    assert_equal "cemu-graphic-packs", catalog.metadata["runtime"]

    body = wua_image(children: [ [ "0005000010102000_v16", :dir ] ])
    game = account.assets.create!(kind: "game", title: "Nintendo Land", filename: "Nintendo Land.wua", byte_size: body.bytesize, status: "processing")
    FileUtils.mkdir_p(game.directory)
    File.binwrite(game.file_path, body)
    ProcessAssetJob.perform_now(game.id)

    get account_assets_path(account)
    assert_response :success
    assert_select "legend", text: "Resolution"
    assert_select "legend", text: "Unrelated", count: 0
    assert_select "option[selected][value='960x540']"
    assert_select "input[type=checkbox][checked]", count: 0

    path = graphic_packs_account_asset_path(account, game)
    patch path, params: { catalog_id: catalog.id, packs: {
      "0" => { enabled: "1", path: "NintendoLand/Resolution", presets: { "0" => "960x540" } },
      "1" => { enabled: "1", path: "NintendoLand/Unrelated" }
    } }
    assert_response :see_other
    metadata = game.reload.as_kiosk_json.fetch(:metadata)
    assert_equal catalog.id.to_s, metadata["graphic_packs_asset"]
    assert_equal [ { "path" => "NintendoLand/Resolution", "presets" => { "" => "960x540" } } ], metadata["graphic_packs"]

    patch path, params: { catalog_id: catalog.id }
    assert_response :see_other
    assert_empty game.reload.metadata["graphic_packs"]
  end
end
