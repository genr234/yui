# The file behind a shared link: GET /s/:token/media (inline, with Range
# support so videos play and seek on every browser) and /s/:token/download.
# Streams from Active Storage like ActiveStorage::Blobs::ProxyController, but
# looks the file up by the share, so an expired or removed link stops working
# at once instead of living on as a permanent blob URL.
class ShareMediaController < ActionController::Base
  include ActiveStorage::Streaming
  include ActiveStorage::DisableSession

  CACHE_FOR = 10.minutes

  before_action :set_blob

  def show
    serve
  end

  def download
    serve(disposition: "attachment")
  end

  private

  def set_blob
    @share = Share.live.find_by(token: params[:token].to_s)
    @blob = @share&.media&.blob
    head :not_found unless @blob
  end

  def serve(disposition: nil)
    response.headers["X-Robots-Tag"] = "noindex"
    response.headers["X-Content-Type-Options"] = "nosniff"
    if request.headers["Range"].present?
      send_blob_byte_range_data @blob, request.headers["Range"], disposition: disposition
    else
      expires_in CACHE_FOR, public: true
      response.headers["Accept-Ranges"] = "bytes"
      response.headers["Content-Length"] = @blob.byte_size.to_s
      send_blob_stream @blob, disposition: disposition
    end
  end
end
