# The asset library on the account page: the list (refreshed as a Turbo Frame while
# anything is moving) and deletion. Uploads go through AssetUploadsController.
class AssetsController < ApplicationController
  before_action :require_recent_authentication, only: %i[update destroy graphic_packs]
  before_action :set_account

  def index
    @assets = @account.assets.includes(:kiosk_assets).order(created_at: :desc)
    @kiosks = @account.kiosks.order(:name)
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
    if params.key?(:spatial_upscaling) && (CemuGraphicPacks.game?(game) || DolphinPatch.game?(game))
      metadata = game.metadata.merge("spatial_upscaling" => params[:spatial_upscaling] == "1")
      metadata["show_performance"] = params[:show_performance] == "1" if params.key?(:show_performance)
      if params.key?(:lossless_scaling)
        scaler = @account.assets.ready.find_by(id: params[:lossless_scaling], kind: "runtime") if params[:lossless_scaling].present?
        if params[:lossless_scaling].present? && scaler&.metadata&.fetch("runtime", nil) != "lossless-scaling"
          return redirect_to library, alert: "That Lossless Scaling runtime is not available.", status: :see_other
        end
        metadata = metadata.except("lossless_scaling", "lossless_scaling_setup")
        metadata["lossless_scaling"] = scaler.id.to_s if scaler
        metadata["lossless_scaling_setup"] = true if scaler && params[:lossless_scaling_setup] == "1"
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
    metadata = game.metadata.except("dolphin_patch_id", "dolphin_patch_ini")
    if params[:patch_id].present?
      asset = @account.assets.find_by(id: params[:patch_id])
      patch = asset && DolphinPatch.compatible([ asset ], game).first
      ini = DolphinPatch.read(patch.file_path) if patch&.file_path&.file?
      return redirect_to library, alert: "That patch does not match this disc ID.", status: :see_other unless ini

      metadata = metadata.merge("dolphin_patch_id" => patch.id.to_s, "dolphin_patch_ini" => ini)
    end
    game.update!(metadata: metadata)
    game.request_kiosk_reconcile!
    redirect_to library, notice: "Saved Dolphin patch for #{game.title}. Changes apply on the next launch.", status: :see_other
  end

  def set_account
    @account = Account.find(params[:account_id])
  end
end
