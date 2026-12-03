class CreateShares < ActiveRecord::Migration[8.1]
  def change
    create_table :shares do |t|
      t.references :account, null: false, foreign_key: true
      t.references :kiosk, null: false, foreign_key: true
      t.references :play_session, foreign_key: { on_delete: :nullify }
      t.references :player, foreign_key: { on_delete: :nullify }
      t.string :token, null: false
      t.string :kind, null: false
      t.string :content_type, null: false
      t.string :status, null: false, default: "uploading"
      t.bigint :byte_size, null: false
      t.bigint :received_bytes, null: false, default: 0
      t.integer :width
      t.integer :height
      t.float :secs
      t.string :player_name
      t.datetime :expires_at, null: false
      t.timestamps
    end
    add_index :shares, :token, unique: true
    add_index :shares, [ :kiosk_id, :status, :updated_at ]
    add_index :shares, :expires_at

    add_column :accounts, :shares_enabled, :boolean, null: false, default: true
  end
end
