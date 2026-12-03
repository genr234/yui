module Api
  module Kiosk
    # Saved sessions for the kiosk's account: save who is playing, list them
    # for Jump back in, look one up from a scanned ticket, and bring one back
    # in the kiosk's active play session.
    class SavedSessionsController < BaseController
      LIST_LIMIT = 30

      before_action :set_play_session, only: [ :create, :restore, :end_restore, :claim ]
      before_action :set_saved_session, only: [ :show, :destroy ]

      # GET /api/kiosk/saved_sessions[?app_id=&limit=]
      def index
        scope = current_account.saved_sessions.recent.includes(:kiosk, :tickets)
        scope = scope.where(app_id: params[:app_id]) if params[:app_id].present?
        limit = params[:limit].to_i.clamp(1, LIST_LIMIT) if params[:limit].present?
        play_session = current_kiosk.play_sessions.active.first
        render json: scope.limit(limit || LIST_LIMIT).map { |saved| saved.as_kiosk_json(base_url: request.base_url, play_session: play_session) }
      end

      # GET /api/kiosk/saved_sessions/:id
      def show
        render json: @saved_session.as_kiosk_json(base_url: request.base_url, play_session: current_kiosk.play_sessions.active.first)
      end

      # GET /api/kiosk/saved_sessions/ticket/:token: a ticket the kiosk camera
      # read. Only the account's own tickets are found here.
      def ticket
        ticket = SessionTicket.find_by_token(params[:token])
        saved = ticket&.saved_session
        return render json: { error: "not_found" }, status: :not_found unless saved
        return render json: { error: "other_account" }, status: :forbidden unless saved.account_id == current_account.id

        render json: saved.as_kiosk_json(base_url: request.base_url, play_session: current_kiosk.play_sessions.active.first)
      end

      # POST /api/kiosk/play_sessions/:play_session_id/saved_sessions
      # { app_id, app_name, key, title, art_url, resume, seats: [{ player_id, label, data }], saved_session_id }
      # With saved_session_id the saved session is updated (same tickets for
      # players who hold one). Every player gets their ticket on the phone.
      def create
        body = request.request_parameters
        existing = current_account.saved_sessions.find_by(id: body["saved_session_id"]) if body["saved_session_id"].present?
        if body["saved_session_id"].present? && !existing
          return render json: { error: "not_found" }, status: :not_found
        end

        saved = SavedSession.save_from!(
          @play_session,
          app_id: body["app_id"], app_name: body["app_name"], key: body["key"], title: body["title"],
          art_url: body["art_url"], resume: body["resume"], seats: Array(body["seats"]), saved_session: existing
        )
        hand_out_tickets(saved, show: ActiveModel::Type::Boolean.new.cast(body["show"]))
        render json: saved.as_kiosk_json(base_url: request.base_url, play_session: @play_session), status: existing ? :ok : :created
      rescue SavedSession::InvalidSave => error
        render json: { error: error.message }, status: :unprocessable_content
      rescue ActiveRecord::RecordInvalid => error
        render json: { error: "validation_failed", details: error.record.errors.to_hash }, status: :unprocessable_content
      end

      # POST /api/kiosk/play_sessions/:play_session_id/restore { saved_session_id }
      # Its tickets can be claimed in this play session from now on.
      def restore
        saved = current_account.saved_sessions.find_by(id: params[:saved_session_id])
        return render json: { error: "not_found" }, status: :not_found unless saved

        saved.restore_in!(@play_session)
        render json: saved.as_kiosk_json(base_url: request.base_url, play_session: @play_session)
      end

      # DELETE /api/kiosk/play_sessions/:play_session_id/restore
      def end_restore
        SavedSession.where(restoring_play_session_id: @play_session.id).update_all(restoring_play_session_id: nil, updated_at: Time.current)
        head :no_content
      end

      # POST /api/kiosk/play_sessions/:play_session_id/players/:player_id/ticket { ticket_id }
      # A phone that came back without its ticket picked its name on the
      # welcome screen: it becomes that ticket's player.
      def claim
        player = @play_session.players.active.find_by(id: params[:player_id])
        saved = @play_session.restoring_saved_session
        ticket = saved&.tickets&.find_by(id: params[:ticket_id])
        return render json: { error: "not_found" }, status: :not_found unless player && ticket

        @play_session.claim_ticket!(player, ticket)
        head :no_content
      end

      # DELETE /api/kiosk/saved_sessions/:id
      def destroy
        @saved_session.destroy
        head :no_content
      end

      private

      def set_play_session
        @play_session = current_kiosk.play_sessions.active.find_by(id: params[:play_session_id])
        render json: { error: "not_found" }, status: :not_found unless @play_session
      end

      def set_saved_session
        @saved_session = current_account.saved_sessions.find_by(id: params[:id])
        render json: { error: "not_found" }, status: :not_found unless @saved_session
      end

      # Each player's phone gets their ticket; `show` opens it there (the
      # game ended), otherwise the phone keeps it in its menu.
      def hand_out_tickets(saved, show:)
        saved.tickets.each do |ticket|
          ticket.players.where(play_session_id: @play_session.id).active.find_each do |player|
            PlaySessionChannel.broadcast_to(player, { type: "ticket", show: show, ticket: ticket.as_pad_json(base_url: request.base_url) })
          end
        end
      end
    end
  end
end
