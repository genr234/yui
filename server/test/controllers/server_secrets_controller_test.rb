require "test_helper"

class ServerSecretsControllerTest < ActionDispatch::IntegrationTest
  test "secret changes require a recent passkey and login returns to Secrets" do
    sign_in_with_passkey
    travel 11.minutes

    get secrets_path
    assert_redirected_to login_path
    assert_no_difference "ServerSecret.count" do
      patch secrets_path, params: { walletwallet_api_key: "rejected-key" }
      assert_redirected_to login_path
    end
    post login_options_path
    assert_response :success
    options = JSON.parse(response.body)
    credential = @passkey_client.get(
      challenge: options.fetch("challenge"),
      allow_credentials: options.fetch("allowCredentials").pluck("id"),
      user_verified: true
    )
    post login_path, params: { public_key_credential: credential.to_json }
    assert_redirected_to secrets_path
    follow_redirect!
    assert_response :success

    patch secrets_path, params: { walletwallet_api_key: "saved-key" }
    assert_redirected_to secrets_path
    delete logout_path
    assert_no_difference "ServerSecret.count" do
      delete secrets_path
      assert_redirected_to login_path
    end
  end

  test "a saved key stays encrypted, overrides the environment key, and can be replaced or removed" do
    previous = ENV["WALLETWALLET_API_KEY"]
    ENV["WALLETWALLET_API_KEY"] = "fallback-key"
    sign_in_with_passkey

    patch secrets_path, params: { walletwallet_api_key: "  initial-key  " }
    assert_response :see_other
    follow_redirect!
    assert_select "strong", "Saved in Yui"
    assert_select "input[type=password]:not([value])", count: 1
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_not_includes response.body, "initial-key"
    assert_not_includes response.body, "fallback-key"
    assert_equal "initial-key", ServerSecret.walletwallet_key
    ciphertext = ServerSecret.connection.select_value("SELECT secret_value FROM server_secrets")
    assert_not_includes ciphertext, "initial-key"

    patch secrets_path, params: { walletwallet_api_key: "not a key" }
    assert_equal "initial-key", ServerSecret.walletwallet_key
    assert_no_difference "ServerSecret.count" do
      patch secrets_path, params: { walletwallet_api_key: "replacement-key" }
      assert_response :see_other
    end
    assert_equal "replacement-key", ServerSecret.walletwallet_key

    delete secrets_path
    assert_response :see_other
    follow_redirect!
    assert_select "strong", "Set by server environment"
    assert_equal "fallback-key", ServerSecret.walletwallet_key
  ensure
    ENV["WALLETWALLET_API_KEY"] = previous
  end
end
