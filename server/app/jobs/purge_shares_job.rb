# Removes shared links past their expiry, and uploads that stopped coming in.
class PurgeSharesJob < ApplicationJob
  queue_as :default

  def perform
    Share.expired.find_each(&:destroy)
    Share.stale_uploads.find_each(&:destroy)
  end
end
