# Public pages for shared snapshots and clips: GET /s/:token. No login; the
# token is the only key. Expired or removed links show a short "gone" page.
class SharesController < ActionController::Base
  layout false

  def show
    @share = Share.live.find_by(token: params[:token].to_s)
    return render :gone, status: :not_found unless @share

    response.headers["X-Robots-Tag"] = "noindex"
    response.headers["Referrer-Policy"] = "no-referrer"
  end
end
