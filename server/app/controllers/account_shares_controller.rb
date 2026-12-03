# The account owner takes a shared link down (DELETE /accounts/:account_id/shares/:id).
class AccountSharesController < ApplicationController
  def destroy
    account = Account.find(params[:account_id])
    account.shares.find_by!(token: params[:id].to_s).destroy
    redirect_to account_path(account, anchor: "shares"), notice: "Link removed."
  end
end
