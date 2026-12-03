class CreateServerSecrets < ActiveRecord::Migration[8.1]
  def change
    create_table :server_secrets do |t|
      t.string :name, null: false, index: { unique: true }
      t.text :secret_value, null: false
      t.timestamps
    end
  end
end
