# Push Notifications with the v4 API

HCB sends push notifications through [Expo's push service](https://docs.expo.dev/push-notifications/sending-notifications/). An app registers each device it's signed in on, and HCB sends to all of the user's devices.

Both endpoints need the `push_tokens:write` scope when the token is `restricted` (see [`scopes.md`](./scopes.md)).

## Register a Device

```
POST /api/v4/user/push_tokens
```

| Param | Required | Description |
|-------|----------|-------------|
| `token` | yes | The device's Expo push token, like `ExponentPushToken[…]`. |

Returns `201` with a `push_token` object, which has an `id` but leaves out the token. Registering the same token again is safe, so call this after sign in and whenever the app opens. If someone else was signed in on the device, it moves to the current user.

## Remove a Device

```
DELETE /api/v4/user/push_tokens?token=ExponentPushToken[…]
```

Call this **before** revoking the API token on sign out. Returns `404` if the device isn't registered to the current user.

HCB also stops sending to a device when the user no longer has a login for the app that registered it, or when Expo says the app was uninstalled.

## Notifications

| `data.type` | Sent when | Other fields in `data` |
|-------------|-----------|------------------------|
| `missing_receipt` | A charge on the user's card is approved and needs a receipt. | `transaction_id`, the `txn_…` ID to add the receipt to. |

`missing_receipt` is behind the `receipt_push_notifications` feature flag. Users who turned off charge notifications don't get it.
