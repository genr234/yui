require "test_helper"

class AccountSharesTest < ActionDispatch::IntegrationTest
  include PlaySessionTestHelper

  teardown { Share.find_each(&:destroy) }

  def ready_share(kiosk, player_name: "Ann")
    share = Share.create!(account: kiosk.account, kiosk: kiosk, kind: "photo", byte_size: 4, player_name: player_name)
    share.append_chunk!(0, "\xFF\xD8\xFF\xE0".b)
    share
  end

  test "the account page lists shared links and the owner can take one down" do
    sign_in_with_passkey
    kiosk = create_kiosk(name: "Arcade kiosk")
    share = ready_share(kiosk)

    get account_path(kiosk.account)
    assert_response :success
    assert_includes response.body, "Shared Links"
    assert_includes response.body, share_path(share.token)
    assert_includes response.body, "by Ann"

    delete account_share_path(kiosk.account, share.token)
    assert_redirected_to account_path(kiosk.account, anchor: "shares")
    assert_nil Share.find_by(id: share.id)
  end

  test "taking a link down needs a login" do
    User.create!(name: "Admin", webauthn_id: "admin")
    kiosk = create_kiosk
    share = ready_share(kiosk)
    delete account_share_path(kiosk.account, share.token)
    assert Share.exists?(share.id)
  end

  test "the owner can turn shared links off" do
    sign_in_with_passkey
    kiosk = create_kiosk
    patch account_path(kiosk.account), params: { account: { shares_enabled: "0" } }
    assert_not kiosk.account.reload.shares_enabled?
  end
end
