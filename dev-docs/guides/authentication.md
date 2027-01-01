# Authentication on HCB
HCB’s authentication system is an awkward hodgepodge of systems, built one on top of the other. I’m going to start off by listing the models and their purposes:

* [`Login`](https://github.com/hackclub/hcb/blob/main/app/models/login.rb): stores information about an attempt to log in, whether successful or not. It’s created when someone enters their email address and either expires or ends after they’ve provided one or two factors of authentication, which creates a [`User::Session`](https://github.com/hackclub/hcb/blob/main/app/models/user/session.rb).
* [`LoginCode`](https://github.com/hackclub/hcb/blob/main/app/models/login_code.rb): a temporary code sent via email to users. They can use this code as an authentication factor.
  * [`LoginCodeService::Request`](https://github.com/hackclub/hcb/blob/main/app/services/login_code_service/request.rb) confusingly can also send SMS login codes, however, these don’t have an associated [`LoginCode`](https://github.com/hackclub/hcb/blob/main/app/models/login_code.rb) record and are done through Twilio. 
* [`User::Totp`](https://github.com/hackclub/hcb/blob/main/app/models/user/totp.rb): a TOTP credential that users can use to log in. One-per-user.
* [`WebauthnCredential`](https://github.com/hackclub/hcb/blob/main/app/models/webauthn_credential.rb): a WebAuthn credential that users can use to log in, eg. a fingerprint or a Yubikey. Users can have multiple.
* [`User::Session`](https://github.com/hackclub/hcb/blob/main/app/models/user/session.rb): created after a successful [`Login`](https://github.com/hackclub/hcb/blob/main/app/models/login.rb). Has a `session_token` that is set as a browser cookie.

## Logging in

Logging in starts in the [`LoginsController`](https://github.com/hackclub/hcb/blob/main/app/controllers/logins_controller.rb); the `new` route renders the page for users to enter their email (`/users/auth` points there). That form submits to the `create` route, which will create a [`Login`](https://github.com/hackclub/hcb/blob/main/app/models/login.rb) record.

From there, it’ll set a cookie that’ll act as the “browser token”. It will be used to make sure that this [`Login`](https://github.com/hackclub/hcb/blob/main/app/models/login.rb) record is only used in this browser.

`continue_login` then picks a method by replaying the factors from the user's previous completed login (`User#preferred_login_methods`), skipping any already used on this [`Login`](https://github.com/hackclub/hcb/blob/main/app/models/login.rb) and any not currently available. It redirects to `email_login_path`, `sms_login_path`, `totp_login_path`, or `security_key_login_path` accordingly, or to `choose_login_preference_login_path` when nothing from the previous login applies (including the first login). There is no stored preference: SMS is offered whenever the user's `phone_number_verified` is true (see `Login#sms_available?`).

`email_login_path` and `sms_login_path` send the user a login code by that channel and render a form for them to enter it.

`totp_login_path` renders a form for users to input their one time password.

`set_login_preference` simply gives users a list of options to set their `login_preference` by POST-ing to `choose_login_preference`.

The forms on both `login_code_login_path` and `totp_login_path` submit to `complete_login_path`. 

The complete method does two things:

1) It verifies whether what the user inputted is valid. Is it a valid login code, one time password, etc? Once verified, it will mark that method as completed on the login record as follows: `@login.update(authenticated_with_webauthn: true)`. This is done so that we can keep track of unique factors used for two factor authentication.
2) If possible, it transitions the [`Login`](https://github.com/hackclub/hcb/blob/main/app/models/login.rb) record to complete. This is done when the user has authenticated with the required number of factors (1 or 2, depending on if 2FA is enabled). That is determined in an AASM state guard clause on the [`Login`](https://github.com/hackclub/hcb/blob/main/app/models/login.rb) model.

Lastly, if the login is complete, this line signs the user in:

```ruby
@login.update(user_session: create_session(user: @login.user, verified: true, fingerprint_info:))
```

### WebAuthn

WebAuthn credentials are done slightly differently to login codes and TOTPs. Instead of having a dedicated path, when the user submits the form on `new_login_path` or selects _Security key / fingerprint_ on `choose_login_preference`, we make a fetch request to `/users/webauthn/auth_options` to see if they have a WebAuthn credential available and then prompt them to use it on that page. If anything in that stage fails, we submit the form as usual to `create_login_path`. 

If WebAuthn is available and the security key works in the browser, we make a request to `complete_login_path` or `complete_logins_path`. The reason for `complete_logins_path` is that if this is the form where you input your email, a [`Login`](https://github.com/hackclub/hcb/blob/main/app/models/login.rb) record won’t have been created.

With 2FA on, a key counts as one factor by default. Users can turn on `User#use_passkey_as_both_factors` to let a key count as both: having it is one, and it verifying its user (a fingerprint, face or PIN) is the other. A key still has to earn this by being used once, verified, on a login that also used an emailed code, which sets `WebauthnCredential#trusted_as_both_factors_at`. Adding a key only takes a signed-in session, so counting new keys straight away would let a stolen session get past 2FA for good. Only the emailed code counts because it's the one method a signed-in session can't set up for itself. `/users/webauthn/auth_options` asks a key to verify its user only for people who turned this on. Some password managers report that they verified the user just for being unlocked, which is why this is off by default.

We use GitHub’s [`@github/webauthn-json`](https://github.com/github/webauthn-json) package and most of this logic is contained in [`webauthn_auth_controller.js`](https://github.com/hackclub/hcb/blob/main/app/javascript/controllers/webauthn_auth_controller.js).

## Fingerprinting

We fingerprint every user session using [`@fingerprintjs/fingerprintjs`](https://github.com/fingerprintjs/fingerprintjs). This is passed into the [`User::Session`](https://github.com/hackclub/hcb/blob/main/app/models/user/session.rb) created inside of `complete_login_path`.

\- [@sampoder](https://github.com/sampoder)
