require "test_helper"

class SavedSessionTest < ActiveSupport::TestCase
  include PlaySessionTestHelper

  setup do
    @kiosk = create_kiosk
    @play_session = start_session(@kiosk)
    @ann, = join_player(@play_session, name: "Ann", color: "red", avatar: "🐸")
    @bo, = join_player(@play_session, name: "Bo", color: "green")
  end

  def save!(seats: [ { player_id: @bo.id, label: "Wii Remote 1", data: { remote: 0 } }, { player_id: @ann.id, label: "Wii Remote 2" } ], **options)
    SavedSession.save_from!(@play_session, app_id: "dev.genr.wii-arcade", app_name: "Wii Arcade", key: "asset-7",
      title: "Mario Kart Wii", resume: { assetId: "7" }, seats: seats, **options)
  end

  test "tickets copy each player from the session, in the order the app gave" do
    saved = save!

    bo, ann = saved.tickets
    assert_equal [ "Bo", "green", 2, false, "Wii Remote 1", { "remote" => 0 } ], [ bo.name, bo.color, bo.slot, bo.host, bo.label, bo.parsed_data ]
    assert_equal [ "Ann", "red", "🐸", 1, true, 1 ], [ ann.name, ann.color, ann.avatar, ann.slot, ann.host, ann.position ]
    assert_equal({ "assetId" => "7" }, saved.parsed_resume)
    assert_equal bo, @bo.reload.session_ticket
  end

  test "saving again keeps a returning player's ticket and drops the one who left" do
    saved = save!
    ann_token = saved.tickets.find_by(name: "Ann").token
    cy, = join_player(@play_session, name: "Cy", color: "teal")

    again = save!(saved_session: saved, seats: [ { player_id: @ann.id }, { player_id: cy.id } ])

    assert_equal saved.id, again.id
    assert_equal [ "Ann", "Cy" ], again.tickets.map(&:name)
    assert_equal ann_token, again.tickets.first.token
    assert_equal 0, again.tickets.first.position
    assert_nil @bo.reload.session_ticket
  end

  test "a player who is not in the session can't be put on a ticket" do
    other_session = start_session
    stranger, = join_player(other_session, name: "Zed")

    error = assert_raises(SavedSession::InvalidSave) { save!(seats: [ { player_id: stranger.id } ]) }
    assert_equal "unknown_player", error.message
    assert_equal 0, SavedSession.count
  end

  test "claiming a ticket brings back the name, colour, avatar, seat and host" do
    saved = save!(seats: [ { player_id: @ann.id }, { player_id: @bo.id } ])
    @play_session.end!
    later = start_session(@kiosk)
    stranger, = join_player(later, name: "Dee", color: "red") # host, seat 1, has Ann's colour
    saved.restore_in!(later)
    phone, = join_player(later, name: "New phone", color: "blue")

    later.claim_ticket!(phone, saved.tickets.find_by(name: "Ann"))

    phone.reload
    assert_equal [ "Ann", "🐸" ], [ phone.name, phone.avatar ]
    assert_not_equal "red", phone.color, "Dee already has red"
    assert phone.host?
    assert_not stranger.reload.host?
    assert_equal 2, phone.slot, "seat 1 is Dee's, so Ann keeps the one she got"
  end

  test "a ticket moves to the newest phone that opens it, and only while it is being restored" do
    saved = save!
    ticket = saved.tickets.first
    assert_raises(ArgumentError) { @play_session.claim_ticket!(@ann, ticket) }

    saved.restore_in!(@play_session)
    @play_session.claim_ticket!(@ann, ticket)

    assert_equal ticket, @ann.reload.session_ticket
    assert_nil @bo.reload.session_ticket, "Bo's phone gave the ticket up"
  end

  test "ending the play session stops the restore" do
    saved = save!
    saved.restore_in!(@play_session)

    @play_session.end!

    assert_nil saved.reload.restoring_play_session
  end
end
