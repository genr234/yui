# The account owner forgets a saved session and its tickets
# (DELETE /accounts/:account_id/saved_sessions/:id).
class AccountSavedSessionsController < ApplicationController
  def destroy
    account = Account.find(params[:account_id])
    account.saved_sessions.find(params[:id]).destroy
    redirect_to account_path(account, anchor: "saved-sessions"), notice: "Saved session removed."
  end
end
