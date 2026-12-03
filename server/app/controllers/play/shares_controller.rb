# Phone side of shared links: a player puts a snapshot or clip they already
# have on their phone online and gets a public link (/s/:token).
#
#   POST   /play/:code/shares              { kind, byte_size, width?, height?, secs? }
#   PUT    /play/:code/shares/:token?offset=N   raw bytes (at most Share::CHUNK_BYTES)
#   GET    /play/:code/shares/:token       where an upload is (to resume)
#   DELETE /play/:code/shares/:token       the player takes their link down
#
# Every answer carries `pace_kbps`: the phone waits between chunks so that all
# uploads through one kiosk stay inside its budget (see Share).
#
# Auth and CSRF as in PlayController#join: the SameSite=Lax player cookie plus
# a same-origin check. JSON calls must be application/json; chunk PUTs carry
# raw bytes, so they must send `X-Yui-Pad: 1` instead (a cross-origin fetch
# with a custom header needs a CORS preflight, which is never answered).
#
# Only creating a share needs the session to still be running; finishing,
# checking and removing one go by the share's token and the player cookie, so
# an upload started just before the kiosk ended the session still completes.
module Play
  class SharesController < PlayController
    PAD_HEADER = "X-Yui-Pad".freeze

    skip_forgery_protection
    skip_before_action :set_play_session, only: [ :append, :show, :destroy ]
    before_action :verify_same_origin_json!, only: :create
    before_action :verify_same_origin_upload!, only: [ :append, :show, :destroy ]
    before_action :require_player, only: :create
    before_action :set_share, only: [ :append, :show, :destroy ]

    rate_limit to: 12, within: 1.minute, only: :create,
      with: -> { render json: { error: "rate_limited" }, status: :too_many_requests }

    def create
      account = @play_session.kiosk.account
      return render json: { error: "shares_off" }, status: :forbidden unless account.shares_enabled?
      if @player.shares.where(play_session: @play_session).count >= Share::PER_PLAYER_LIMIT
        return render json: { error: "too_many" }, status: :too_many_requests
      end

      share = Share.create!(
        account: account,
        kiosk: @play_session.kiosk,
        play_session: @play_session,
        player: @player,
        player_name: @player.name,
        kind: params.require(:kind).to_s,
        byte_size: params.require(:byte_size).to_i,
        width: params[:width].presence&.to_i,
        height: params[:height].presence&.to_i,
        secs: params[:secs].presence&.to_f
      )
      render json: share.as_pad_json(base_url: request.base_url), status: :created
    rescue ActiveRecord::RecordInvalid => error
      render_invalid(error.record)
    end

    def append
      return render json: @share.as_pad_json(base_url: request.base_url) if @share.ready?

      offset = Integer(params.require(:offset), 10)
      data = request.body.read(Share::CHUNK_BYTES + 1).to_s.b
      @share.with_lock { @share.append_chunk!(offset, data) }
      render json: @share.as_pad_json(base_url: request.base_url)
    rescue ArgumentError, ActionController::ParameterMissing
      render json: { error: "bad_offset" }, status: :bad_request
    rescue Share::OffsetMismatch
      render json: { error: "offset_mismatch", **@share.reload.as_pad_json(base_url: request.base_url) }, status: :conflict
    rescue Share::BadFile => error
      @share.destroy
      render json: { error: error.message }, status: :unprocessable_content
    end

    def show
      render json: @share.as_pad_json(base_url: request.base_url)
    end

    def destroy
      @share.destroy
      head :no_content
    end

    private

    def require_player
      @player = cookie_player
      render json: { error: "not_joined" }, status: :unauthorized unless @player
    end

    # The share, only for the player who made it.
    def set_share
      player = Player.from_cookie(cookies.signed[player_cookie_name])
      @share = player && Share.find_by(token: params[:token].to_s, player_id: player.id)
      render json: { error: "not_found" }, status: :not_found unless @share
    end

    def verify_same_origin_upload!
      return render json: { error: "forbidden_origin" }, status: :forbidden unless request.headers[PAD_HEADER] == "1"

      origin = request.headers["Origin"]
      fetch_site = request.headers["Sec-Fetch-Site"]
      cross_origin = origin.present? && origin != request.base_url
      cross_site_fetch = fetch_site.present? && !%w[same-origin none].include?(fetch_site)
      render json: { error: "forbidden_origin" }, status: :forbidden if cross_origin || cross_site_fetch
    end
  end
end
