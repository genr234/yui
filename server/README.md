# README

This README would normally document whatever steps are necessary to get the
application up and running.

Things you may want to cover:

* Ruby version

* System dependencies

* Configuration

* Database creation

* Database initialization

* How to run the test suite

* Services (job queues, cache servers, search engines, etc.)

* Deployment instructions

* ...

## Session tickets in Apple and Google Wallet

Create a [WalletWallet API key](https://www.walletwallet.dev/signup/), sign in to
the Yui control room, and open **Manage Accounts → Secrets**. Paste the key and
select **Save key**. Yui encrypts the key with Active Record encryption and uses
it without a restart. Keep those encryption keys with your server backups.

You can also set `WALLETWALLET_API_KEY` in the Rails server environment. A key
saved in Yui takes priority; removing it restores the environment key, if set.
No Apple or Google issuer credentials are needed with WalletWallet. Use a public
HTTPS Yui URL for device tests.

Yui sends the player's name, seat, game title, and private QR ticket URL to
WalletWallet only when someone uses an Add to Wallet button. It does not send
avatars or the saved game data. If you forget a saved session in Yui, its QR
code stops working even if the pass is still visible in Wallet.

Without the key, Yui uses directly configured Apple or Google signing, if
available. QR tickets in Yui Pad and on the kiosk do not require any Wallet
provider.
