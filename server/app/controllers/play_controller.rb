# Phone-facing endpoints for Yui Pad. No user login: phones are identified by
# the signed `yui_player` cookie set on join.
#
# Inherits from ActionController::Base (not ApplicationController) so the
# control-room login, the `allow_browser` gate and the app layout don't apply.
#
# CSRF: the only state-changing endpoint is POST /play/:code/join, which the
# static pad app calls with fetch(). The pad is a static file (no Rails-rendered
# meta tag) and the shared contract has no token field, so instead of the Rails
# authenticity token we require all of:
#   * `Content-Type: application/json` (a cross-site HTML form can't send it,
#     and a cross-origin fetch with it needs a CORS preflight we never answer),
#   * a same-origin `Origin` / `Sec-Fetch-Site` header when the browser sends one,
#   * the player cookie being SameSite=Lax (never sent on cross-site POSTs).
class PlayController < ActionController::Base
  PLAYER_COOKIE = :yui_player
  ACCOUNT_COOKIE = :yui_account
  COOKIE_LIFETIME = 1.day
  class_attribute :pad_index, default: Rails.public_path.join("pad", "index.html")

  skip_forgery_protection only: :join

  rate_limit to: 10, within: 1.minute, only: :join,
    with: -> { render json: { error: "rate_limited" }, status: :too_many_requests }

  before_action :verify_same_origin_json!, only: :join

  # /sim shows pads in same-origin iframes; everywhere else the pad stays unframeable.
  content_security_policy(only: :show, if: :sim_request?) do |policy|
    policy.frame_ancestors :self
  end
  before_action :set_play_session, except: [ :home, :show, :elsewhere ]

  # /play with no code: where the installed pad (PWA) opens. The same static
  # pad, which shows its own "join a game" screen when the path has no code.
  def home
    response.headers["Cache-Control"] = "no-cache"
    if pad_index.file?
      send_file pad_index, type: "text/html", disposition: "inline"
    else
      render plain: "Yui Pad hasn't been built yet.", status: :ok
    end
  end

  # Always the pad, even for a code with no live session: the pad asks /info
  # and shows "no game with that code" next to a box for a new one. An old
  # link or an installed app reopening on last night's code never lands on a
  # bare error page.
  def show
    response.headers["Cache-Control"] = "no-cache"
    if pad_index.file?
      send_file pad_index, type: "text/html", disposition: "inline"
    else
      @code = PlaySession.normalize_code(params[:code])
      render :placeholder, layout: false
    end
  end

  # Any other /play/... path (a code of the wrong length, a stray slash):
  # back to the start page, where a code can be typed again.
  def elsewhere
    redirect_to play_home_path
  end

  def info
    player = cookie_player
    link = cookie_link
    render json: {
      account_name: link&.account&.name,
      code: @play_session.code,
      kiosk_name: @play_session.kiosk.name,
      lobby_open: true,
      player: player&.as_player_json,
      # Players may put snapshots and clips online at a link (Play::SharesController).
      shares: @play_session.kiosk.account.shares_enabled?,
      colors_taken: @play_session.players.active.where.not(id: player&.id).distinct.pluck(:color),
      # A ticket of the saved session this kiosk is bringing back (`?ticket=`):
      # the pad offers to jump back in as that player, no form to fill.
      ticket: restoring_ticket&.as_pad_json(base_url: request.base_url)
    }
  end

  def join
    player = cookie_player(include_kicked: true)
    return render json: { error: "kicked" }, status: :forbidden if player&.kicked?

    # The code alone is enough to join; a `qr_token` from a scanned link is ignored.
    ticket = restoring_ticket
    return render json: { error: "ticket_not_here" }, status: :conflict if params[:ticket].present? && !ticket

    player ? rejoin(player, ticket) : first_join(ticket)
  end

  def ice
    player = cookie_player
    return render json: { error: "not_joined" }, status: :unauthorized unless player

    render json: IceConfig.for_player(player)
  end

  private

  # The `ticket` param's ticket, only while this session restores its saved session.
  def restoring_ticket
    return @restoring_ticket if defined?(@restoring_ticket)

    ticket = SessionTicket.find_by_token(params[:ticket]) if params[:ticket].is_a?(String)
    @restoring_ticket = ticket&.saved_session&.restoring_in?(@play_session) ? ticket : nil
  end

  def set_play_session
    @play_session = PlaySession.find_active_by_code(params[:code])
    return if @play_session

    render json: { error: "not_found" }, status: :not_found
  end

  # With a ticket, the player comes back as who they were: name, colour,
  # avatar, seat and host all come from it (PlaySession#claim_ticket!).
  def first_join(ticket = nil)
    attrs = ticket ? { name: ticket.name, color: ticket.color, avatar: ticket.avatar } : { name: params[:name], color: params[:color], avatar: avatar_param }
    player, token = Player.join!(@play_session, **attrs)
    write_player_cookie(player, token)
    player = @play_session.claim_ticket!(player, ticket) if ticket
    render_joined(player)
  rescue ActiveRecord::RecordInvalid => error
    render_invalid(error.record)
  end

  # Rejoin keeps the slot; name, color and avatar may change (avatar: null clears it).
  def rejoin(player, ticket = nil)
    return render_joined(@play_session.claim_ticket!(player, ticket)) if ticket

    player.name = params[:name] if params.key?(:name)
    player.avatar = avatar_param if params.key?(:avatar)
    player.color = @play_session.free_color(params[:color], except: player) if params.key?(:color)
    changed = player.changed?
    return render_invalid(player) unless player.save

    player.broadcast_updated if changed
    render_joined(player)
  end

  # `use_account`: play as the phone's linked account (plan 10). Absent leaves
  # the choice as it was; a phone without a live link always joins as a guest.
  def apply_account_choice(player)
    return unless params.key?(:use_account)

    player.use_account!(ActiveModel::Type::Boolean.new.cast(params[:use_account]) ? cookie_link : nil)
  end

  # An emoji or a selfie data URL (validated by Player). Anything that isn't a
  # string is passed on as text so it fails validation instead of being cast.
  def avatar_param
    value = params[:avatar]
    value.nil? || value.is_a?(String) ? value : value.to_s
  end

  def render_joined(player)
    apply_account_choice(player)
    render json: {
      player: player.as_player_json,
      session: { id: @play_session.id.to_s, code: @play_session.code }
    }
  end

  def render_invalid(record)
    render json: { error: "validation_failed", details: record.errors.to_hash }, status: :unprocessable_content
  end

  # The cookie's player, only if it belongs to this session.
  def cookie_player(include_kicked: false)
    player = Player.from_cookie(cookies.signed[player_cookie_name])
    return unless player && player.play_session_id == @play_session.id
    return if player.kicked? && !include_kicked

    player
  end

  # The phone's live account link (plan 10), or nil.
  def cookie_link
    PhoneLink.from_cookie(cookies.signed[account_cookie_name])
  end

  def account_cookie_name
    n = PadSim.slot(params[:sim])
    n ? :"yui_account_sim#{n}" : ACCOUNT_COOKIE
  end

  def write_account_cookie(link, token)
    cookies.signed[account_cookie_name] = {
      value: PhoneLink.cookie_value(link, token),
      expires: PhoneLink::COOKIE_LIFETIME.from_now,
      httponly: true,
      same_site: :lax,
      secure: Rails.env.production?
    }
  end

  # `yui_player`, or a per-pad cookie for /sim iframes (development and test only, see PadSim).
  def player_cookie_name
    PadSim.cookie_name(params[:sim])
  end

  def sim_request?
    PadSim.slot(params[:sim]).present?
  end

  def write_player_cookie(player, token)
    cookies.signed[player_cookie_name] = {
      value: Player.cookie_value(player, token),
      expires: COOKIE_LIFETIME.from_now,
      httponly: true,
      same_site: :lax,
      secure: Rails.env.production?
    }
  end

  def verify_same_origin_json!
    unless request.media_type == "application/json"
      return render json: { error: "unsupported_media_type" }, status: :unsupported_media_type
    end

    origin = request.headers["Origin"]
    fetch_site = request.headers["Sec-Fetch-Site"]
    cross_origin = origin.present? && origin != request.base_url
    cross_site_fetch = fetch_site.present? && !%w[same-origin none].include?(fetch_site)
    render json: { error: "forbidden_origin" }, status: :forbidden if cross_origin || cross_site_fetch
  end
end
