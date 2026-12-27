# App Store Connect — App Privacy answers

Values to enter under **App Store Connect → your app → App Privacy**. These must
agree with the app's `PrivacyInfo.xcprivacy` (phase 1) and the privacy policy at
`/legal/privacy`. Derived from the phase-1/2 code audit — re-check against the
code, don't just re-copy, when the app's data use changes.

## Does this app collect data? → **Yes**

Six data types are collected, all **linked to the user's identity**, both used
only for **App Functionality**, and **none used for tracking**.

### 1. Contact Info → Email Address
- **Collected:** Yes
- **Linked to identity:** Yes (it *is* the account identifier)
- **Used for tracking:** No
- **Purposes:** App Functionality (authentication)
- Why: sign-in is email + password via the self-hosted Supabase Auth backend.

### 2. Identifiers → Device ID
- **Collected:** Yes
- **Linked to identity:** Yes (stored against the user's push subscription)
- **Used for tracking:** No
- **Purposes:** App Functionality (push notifications)
- Why: the APNs device token is stored (`push_subscriptions`) to deliver
  low-stock/event alerts. Only collected if the user enables notifications.

### 3.–6. User Content → Photos or Videos, Audio Data, Emails or Text Messages, Other User Content
- **Collected:** Yes
- **Linked to identity:** Yes (each sent message stores the sending user)
- **Used for tracking:** No
- **Purposes:** App Functionality (answering customers)
- Why: in companies that connected WhatsApp, members send text, photos, videos,
  documents and voice recordings to customers. They go to the company's VMflow
  server and from there to Meta (WhatsApp Cloud API). Documents are the
  "Other User Content".
- Only what the user picks, takes or records and then sends leaves the device.
  Photos are re-encoded first, which removes the location and other metadata; so
  does the video conversion (a video that cannot be converted goes up unchanged).
- On the device: drafts, unsent messages and downloaded media, all removed on
  sign-out and on a change of account or server, and excluded from backups.

## Everything else → **Not Collected**

Explicitly answer **No** to all other categories, in particular:
- **Usage Data / Analytics** — none. No analytics or tracking SDK is present.
- **Location** — the app stores machine coordinates as *business* data entered by
  the operator; it does **not** collect the device's location. Answer No.
- **Contacts** — the address book is never read. Contact cards in a chat come
  from the customer.
- **Financial Info** — sales figures are the operator's business data about their
  own machines, not the user's personal financial info. Answer No.

## Tracking → **No**
The app does not track users across apps or websites owned by other companies.
`NSPrivacyTracking` is `false` in the manifest, `NSPrivacyTrackingDomains` empty.

## Cross-check
| Artefact | Must say |
|---|---|
| `PrivacyInfo.xcprivacy` | EmailAddress, DeviceID, PhotosorVideos, AudioData, EmailsOrTextMessages, OtherUserContent, linked, non-tracking, app-functionality; `NSPrivacyTracking=false` |
| `/legal/privacy` | account email, APNs token, no tracking, WhatsApp messages and media sent to customers through Meta |
| This questionnaire | the types above, nothing else |

If you ever add analytics, a crash reporter, or an ad SDK, all three change together.
