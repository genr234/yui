# The asset library on the account page: the list (refreshed as a Turbo Frame while
# anything is moving) and deletion. Uploads go through AssetUploadsController.
class AssetsController < ApplicationController
  before_action :require_recent_authentication, only: %i[update destroy graphic_packs discover_patches]
  before_action :set_account

  def index
    @assets = @account.assets.includes(:kiosk_assets).order(created_at: :desc)
    @kiosks = @account.kiosks.order(:name)
    enqueue_missing_dolphin_patches(@assets)
    render partial: "assets/library", locals: { account: @account, assets: @assets, kiosks: @kiosks }
  end

  # Attaches an image (media asset) to a game as its cover, or detaches it (blank cover_for).
  def update
    image = @account.assets.find(params[:id])
    game = @account.assets.where(kind: "game").find_by(id: params[:cover_for].presence) if params[:cover_for].present?
    if params[:cover_for].present? && (game.nil? || !image.image? || !image.ready? || (key = MediaCover.store_file(image.file_path)).nil?)
      return redirect_to account_path(@account, anchor: "asset-library"), alert: "Pick a game, and an image of up to 5 MB."
    end

    metadata = image.metadata.to_h.except("cover_for", "cover_key")
    metadata = metadata.merge("cover_for" => game.id.to_s, "cover_key" => key) if game
    image.update!(metadata: metadata)
    image.request_kiosk_reconcile!
    redirect_to account_path(@account, anchor: "asset-library"), notice: game ? "#{image.title} is now the cover for #{game.title}." : "Removed the cover from #{image.title}."
  end

  def graphic_packs
    game = @account.assets.find(params[:id])
    library = account_path(@account, anchor: "asset-library")
    if (params.key?(:spatial_upscaling) || params.key?(:show_performance)) && game.game? && game.ready?
      metadata = game.metadata.dup
      if params.key?(:spatial_upscaling) && (CemuGraphicPacks.game?(game) || DolphinPatch.game?(game))
        metadata["spatial_upscaling"] = params[:spatial_upscaling] == "1"
      end
      metadata["show_performance"] = params[:show_performance] == "1" if params.key?(:show_performance)
      if params.key?(:lossless_scaling) && (CemuGraphicPacks.game?(game) || DolphinPatch.game?(game))
        scaler = @account.assets.ready.find_by(id: params[:lossless_scaling], kind: "runtime") if params[:lossless_scaling].present?
        if params[:lossless_scaling].present? && scaler&.metadata&.fetch("runtime", nil) != "lossless-scaling"
          return redirect_to library, alert: "That Lossless Scaling runtime is not available.", status: :see_other
        end
        metadata = metadata.except("lossless_scaling", "lossless_scaling_setup", "lossless_scaling_profile")
        if scaler
          metadata["lossless_scaling"] = scaler.id.to_s
          metadata["lossless_scaling_setup"] = true if params[:lossless_scaling_setup] == "1"
          if params[:lossless_scaling_profile].present?
            metadata["lossless_scaling_profile"] = DolphinPatch.sanitize_lossless_profile(params[:lossless_scaling_profile])
          end
        end
      end
      game.update!(metadata: metadata)
      game.request_kiosk_reconcile!
      return redirect_to library, notice: "Saved graphics settings for #{game.title}. Changes apply on the next launch.", status: :see_other
    end
    return save_dolphin_patch(game, library) if DolphinPatch.game?(game)

    catalog = CemuGraphicPacks.latest(@account.assets.ready.where(kind: "runtime"))
    unless CemuGraphicPacks.game?(game) && catalog && params[:catalog_id] == catalog.id.to_s
      return redirect_to library, alert: "The graphic pack list changed. Open the game’s graphic packs and try again.", status: :see_other
    end

    packs = CemuGraphicPacks.compatible(CemuGraphicPacks.read_index(catalog), game.metadata["title_id"])
    selection = CemuGraphicPacks.selection_from(packs, params[:packs])
    game.update!(metadata: game.metadata.merge("graphic_packs" => selection, "graphic_packs_asset" => catalog.id.to_s))
    game.request_kiosk_reconcile!
    redirect_to library, notice: "Saved graphic packs for #{game.title}. Changes apply the next time you start the game.", status: :see_other
  end

  def discover_patches
    game = @account.assets.find(params[:id])
    library = account_path(@account, anchor: "asset-library")
    unless DolphinPatch.game?(game)
      return redirect_to library, alert: "Patch discovery is only available for Wii and GameCube games.", status: :see_other
    end

    patches = DolphinPatch.discover(game.game_id, force: true)
    notice = if patches.any?
      "Found #{patches.size} Dolphin #{"patch".pluralize(patches.size)} for #{game.title}."
    else
      "No online Dolphin patches found for #{game.title} (#{game.game_id}). You can still upload a custom GameINI."
    end
    redirect_to library, notice: notice, status: :see_other
  end

  def destroy
    asset = @account.assets.find(params[:id])
    if asset.imported?
      return redirect_to account_path(@account, anchor: "asset-library"),
        alert: "#{asset.title} is managed by #{asset.linked_account.provider_label}. Remove it from the import, or unlink the account."
    end

    asset.destroy!
    redirect_to account_path(@account, anchor: "asset-library"), notice: "Deleted #{asset.title}."
  end

  private

  def save_dolphin_patch(game, library)
    metadata = game.metadata.except("dolphin_patch_id", "dolphin_patch_ini", "dolphin_patches")
    custom_ini = nil
    custom_patch = nil
    if params[:patch_id].present?
      asset = @account.assets.find_by(id: params[:patch_id])
      custom_patch = asset && DolphinPatch.compatible([ asset ], game).first
      custom_ini = DolphinPatch.read(custom_patch.file_path) if custom_patch&.file_path&.file?
      return redirect_to library, alert: "That patch does not match this disc ID.", status: :see_other unless custom_ini
    end

    discovered_ids = Array(params[:discovered_patches]).map(&:to_s).uniq
    discovered_catalog = discovered_ids.any? ? Array(DolphinPatch.read_cache(game.game_id)) : []
    by_id = discovered_catalog.index_by { |entry| entry["id"] }
    selected_discovered = discovered_ids.filter_map { |id| by_id[id] }.first(DolphinPatch::MAX_SELECTED)

    combined_ini = if selected_discovered.any?
      DolphinPatch.build_ini(selected_discovered, custom_ini: custom_ini)
    else
      custom_ini
    end

    metadata["dolphin_patch_id"] = custom_patch.id.to_s if custom_patch
    metadata["dolphin_patches"] = selected_discovered.map { |entry| entry["id"] } if selected_discovered.any?
    metadata["dolphin_patch_ini"] = combined_ini if combined_ini.present?

    game.update!(metadata: metadata)
    game.request_kiosk_reconcile!
    redirect_to library, notice: "Saved Dolphin patches for #{game.title}. Changes apply on the next launch.", status: :see_other
  end

  def enqueue_missing_dolphin_patches(assets)
    assets.each do |asset|
      next unless DolphinPatch.game?(asset)
      next if DolphinPatch.cached?(asset.game_id)

      key = "dolphin_patches:enqueued:#{asset.game_id}"
      next unless Rails.cache.write(key, true, unless_exist: true, expires_in: 5.minutes)

      DiscoverDolphinPatchesJob.perform_later(asset.game_id)
    end
  end

  def set_account
    @account = Account.find(params[:account_id])
  end
end
