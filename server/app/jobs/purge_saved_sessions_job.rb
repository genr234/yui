# Deletes saved sessions (and their tickets) nobody has played for
# SavedSession::LIFETIME.
class PurgeSavedSessionsJob < ApplicationJob
  queue_as :default

  def perform
    SavedSession.expired.find_each(&:destroy)
  end
end
