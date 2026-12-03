# Auto-discovers Dolphin Gecko patches for a Wii/GameCube disc ID in the background
# and caches them at storage/dolphin_patches/<GAME_ID>.json.
class DiscoverDolphinPatchesJob < ApplicationJob
  queue_as :default

  def perform(game_id, force: false)
    DolphinPatch.discover(game_id, force: force)
  rescue StandardError => error
    Rails.logger.warn("[DiscoverDolphinPatchesJob] #{game_id}: #{error.class}: #{error.message}")
  end
end
