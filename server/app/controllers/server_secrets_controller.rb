class ServerSecretsController < ApplicationController
  before_action :no_store
  before_action :confirm_passkey

  def show
    @saved = ServerSecret.exists?(name: ServerSecret::WALLETWALLET_KEY)
    @environment_key = ENV[ServerSecret::WALLETWALLET_KEY].present?
  end

  def update
    key = params.permit(:walletwallet_api_key)[:walletwallet_api_key].to_s.strip
    unless key.match?(/\A[!-~]{1,1024}\z/)
      return redirect_to secrets_path, alert: "Enter a WalletWallet API key without spaces.", status: :see_other
    end

    secret = ServerSecret.find_or_initialize_by(name: ServerSecret::WALLETWALLET_KEY)
    secret.update!(secret_value: key)
    redirect_to secrets_path, notice: "WalletWallet API key saved.", status: :see_other
  end

  def destroy
    ServerSecret.find_by(name: ServerSecret::WALLETWALLET_KEY)&.destroy!
    redirect_to secrets_path, notice: "Saved WalletWallet API key removed.", status: :see_other
  end

  private

  def confirm_passkey
    return if recently_authenticated?

    session[:return_to] = secrets_path
    redirect_to login_path, alert: "Confirm your passkey to manage server secrets.", status: :see_other
  end
end
