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
    patch path, params: { spatial_upscaling: "1", lossless_scaling: scaler.id, lossless_scaling_setup: "1", show_performance: "1" }
    assert_response :see_other
    assert_equal scaler.id.to_s, game.reload.metadata["lossless_scaling"]
    assert_equal true, game.metadata["spatial_upscaling"]
    assert_equal true, game.metadata["lossless_scaling_setup"]
    assert_equal true, game.metadata["show_performance"]
    assert_equal patch_asset.id.to_s, game.metadata["dolphin_patch_id"]

    patch path, params: { patch_id: scaler.id }
    assert_equal patch_asset.id.to_s, game.reload.metadata["dolphin_patch_id"]
    patch path, params: { patch_id: "" }
    assert_response :see_other
    assert_nil game.reload.metadata["dolphin_patch_ini"]
    assert_equal scaler.id.to_s, game.metadata["lossless_scaling"]
    patch path, params: { spatial_upscaling: "0", lossless_scaling: "", lossless_scaling_setup: "1", show_performance: "1" }
    assert_nil game.reload.metadata["lossless_scaling_setup"]
    assert_equal true, game.metadata["show_performance"], "FPS must be available for a baseline without the helper"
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
