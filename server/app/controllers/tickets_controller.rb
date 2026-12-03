# Session tickets: /t/:token. No login; the token is the only key.
#
# The page is the pad app (it draws avatars and the ticket the same way as
# the rest of the pad), which reads /t/:token/info. While the ticket's saved
# session is being brought back on a kiosk, opening the ticket goes straight
# to that kiosk's game with the ticket, so the phone jumps back in as its
# player. Wallet passes carry the same link in their QR code.
class TicketsController < ActionController::Base
  before_action :set_ticket, except: :show
  after_action :private_headers

  def show
    ticket = SessionTicket.find_by_token(params[:token])
    play_session = ticket&.saved_session&.restoring_play_session
    if play_session&.active?
      return redirect_to "/play/#{play_session.code}?ticket=#{ticket.token}"
    end

    index = PlayController.pad_index
    if index.file?
      send_file index, type: "text/html", disposition: "inline"
    else
      render plain: "Yui Pad hasn't been built yet.", status: :ok
    end
  end

  def info
    play_session = @ticket.saved_session.restoring_play_session
    hosted_wallet = ServerSecret.walletwallet_key.present?
    render json: {
      ticket: @ticket.as_pad_json(base_url: request.base_url),
      play_code: play_session&.active? ? play_session.code : nil,
      wallet: {
        apple: (hosted_wallet || AppleWalletPass.configured?(ENV)) ? "#{request.base_url}/t/#{@ticket.token}/pass.pkpass" : nil,
        google: (hosted_wallet || GoogleWalletPass.configured?(ENV)) ? "#{request.base_url}/t/#{@ticket.token}/google" : nil
      }
    }
  end

  # The Apple Wallet pass (a signed .pkpass).
  def pass
    if (key = ServerSecret.walletwallet_key)
      result = hosted_pass(key)
      return wallet_unavailable unless result

      bytes = result.fetch(:apple)
    elsif AppleWalletPass.configured?(ENV)
      bytes = AppleWalletPass.new(env: ENV).build(@ticket, base_url: request.base_url)
    else
      return head :not_found
    end
    send_data bytes,
      type: AppleWalletPass::CONTENT_TYPE, disposition: "attachment", filename: "yui-ticket.pkpass"
  end

  # Google Wallet: open the save link without exposing the provider key.
  def google
    if (key = ServerSecret.walletwallet_key)
      result = hosted_pass(key)
      return wallet_unavailable unless result

      return redirect_to result.fetch(:google), allow_other_host: true
    end
    return head :not_found unless GoogleWalletPass.configured?(ENV)

    redirect_to GoogleWalletPass.new(env: ENV).save_url(@ticket, base_url: request.base_url), allow_other_host: true
  end

  private

  def hosted_pass(key)
    WalletWalletPass.new(api_key: key).issue(@ticket, base_url: request.base_url)
  end

  def wallet_unavailable
    render plain: "Wallet is unavailable right now. Try again later or use your QR ticket in Yui Pad.", status: :service_unavailable
  end

  def set_ticket
    @ticket = SessionTicket.find_by_token(params[:token])
    head :not_found unless @ticket
  end

  def private_headers
    response.headers["X-Robots-Tag"] = "noindex"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["Cache-Control"] = "no-store"
  end
end
