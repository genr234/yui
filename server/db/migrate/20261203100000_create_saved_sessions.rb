# Saved sessions: who was playing what on a kiosk (names, colours, avatars,
# seats and the app's own resume data), so the group can pick up later. Each
# player gets a ticket with its own token: the QR on the kiosk's "Welcome
# back" screen, on the phone's ticket page and on a Wallet pass.
class CreateSavedSessions < ActiveRecord::Migration[8.1]
  def change
    create_table :saved_sessions do |t|
      t.references :account, null: false, foreign_key: true
      t.references :kiosk, foreign_key: { on_delete: :nullify }
      t.string :app_id, null: false
      t.string :app_name
      t.string :key, null: false
      t.string :title, null: false
      t.string :art_url
      t.text :resume
      # The play session showing this one's "Welcome back" screen right now.
      t.references :restoring_play_session, foreign_key: { to_table: :play_sessions, on_delete: :nullify }, index: { unique: true }
      t.datetime :played_at, null: false
      t.timestamps
    end
    add_index :saved_sessions, [ :account_id, :played_at ]

    create_table :session_tickets do |t|
      t.references :saved_session, null: false, foreign_key: { on_delete: :cascade }
      t.integer :position, null: false
      t.string :token, null: false, index: { unique: true }
      t.string :name, null: false
      t.string :color, null: false
      t.text :avatar
      t.integer :slot
      t.boolean :host, default: false, null: false
      t.string :label
      t.text :data
      t.timestamps
    end

    add_reference :players, :session_ticket, foreign_key: { on_delete: :nullify }
  end
end
