class ServerSecret < ApplicationRecord
  WALLETWALLET_KEY = "WALLETWALLET_API_KEY"

  encrypts :secret_value

  def self.walletwallet_key
    find_by(name: WALLETWALLET_KEY)&.secret_value || ENV[WALLETWALLET_KEY].presence
  end
end
