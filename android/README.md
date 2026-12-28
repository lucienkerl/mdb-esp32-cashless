# VMflow Android App

Native Android companion app for vending machine operators. Built with Kotlin + Jetpack Compose + Material 3.

## Features

- **Dashboard** — KPI cards (revenue, sales, machine status, stock alerts), quick actions, recent sales feed
- **Machine Management** — Browse machines sorted by stock urgency, view per-machine details (overview, trays, sales history)
- **Tray Configuration** — Full CRUD for machine tray slots: add single/batch, edit, delete, quick stock adjustments
- **Refill Wizard** — Multi-step guided refill tour (pack, refill per machine, summary) optimized for one-handed field use; planned slot re-assignments show as change notes the refiller accepts and confirms at the machine
- **Products** — Catalogue tab: search, create and edit products (name, price, category, barcodes, discontinued) with a photo taken right there with the camera or picked from the gallery. A barcode the warehouse intake does not know can be turned into a new product on the spot, pre-filled with the barcode and a name from Open Food Facts
- **Deals** — Retailer offers matching your products (from the dashboard banner or the top-bar tag icon): grouped by validity so offers that only start later are clearly marked ("valid from Mon, 28.09."), plus pin/archive, NEW markers and a purchase-price (EK) comparison
- **Customer inbox** — Reports and product wishes from the machines' QR pages, and WhatsApp chats where the company has connected a number: text, photos, videos, voice messages, documents, reactions. Shows which colleague has a chat open or is typing, and holds a reply back when someone else answered in the meantime
- **Push notifications** — Per event and channel (push, email), a tap opens the right screen. Needs Firebase values at build time, see below

## Setup

### Prerequisites

- Android Studio Ladybug (2024.2) or later
- Android SDK 26+ (Android 8.0)
- A running VMflow backend (Supabase + MQTT via Docker)

### Steps

1. Open the `android/` folder in Android Studio
2. Configure your Supabase credentials in `gradle.properties`:
   ```properties
   SUPABASE_URL=http://10.0.1.181:8000
   SUPABASE_ANON_KEY=your-anon-key-here
   ```
3. Sync Gradle and run on a device or emulator

### Build Configuration

Supabase URL and anon key are injected via `BuildConfig` fields defined in `app/build.gradle`. You can override them in `gradle.properties` or pass them as Gradle properties:

```bash
./gradlew assembleRelease -PSUPABASE_URL=https://your-instance.supabase.co -PSUPABASE_ANON_KEY=your-key
```

### Push notifications (optional)

Push needs the values of a Firebase Android app with the package name
`de.kerlhandel.app`, as Gradle properties or environment variables. There is no
`google-services.json`. Without them the app builds and runs, just without push.

| Name | Where (Firebase console, project settings) |
|------|------|
| `FIREBASE_PROJECT_ID` | Project ID |
| `FIREBASE_APPLICATION_ID` | App ID (`1:…:android:…`) |
| `FIREBASE_API_KEY` | Web API key |
| `FIREBASE_SENDER_ID` | Project number |

The defaults in `app/build.gradle` are the Firebase project **VMflow**
(`vmflow-29de5`), whose service account the VMflow Push Relay uses; only
`FIREBASE_API_KEY` has to come from outside (GitHub secret of the same name for
the App Release workflow, or `~/.gradle/gradle.properties` locally). A
server with its own Firebase project overrides all four.

The server (or the push relay) must send through the same Firebase project.

## Installing without the Play Store (APK)

GitHub Actions → **App Release** (`test` or `release`, `apk` ticked) also builds a
signed release APK and publishes it as a GitHub Release (`android-apk-*`). Setup and the signing-key caveat when the
Play Store is added later: [docs/android/apk-release.md](../docs/android/apk-release.md).

## Releasing to Google Play

Releases go out through GitHub Actions → **App Release**, together with iOS
(same version, build number and release notes): see
[docs/app-release.md](../docs/app-release.md). It runs the fastlane lanes in
`fastlane/Fastfile`: `closed` (closed test), `release` (production), `promote`
(move the tested build to production without rebuilding) and `metadata`.

The one-time account, keystore and service-account setup — and the fact that
Play requires the very first upload to go through the console by hand — is in
[docs/android/play-console-setup.md](../docs/android/play-console-setup.md).

Do not upload from your machine: CI passes the shared version and build number
(`VMFLOW_VERSION` / `VMFLOW_BUILD`), and a local upload burns a number CI cannot reuse.
Local release builds come out unsigned on purpose when the keystore env vars
are absent.

## Architecture

- **MVVM** pattern with Jetpack Compose + ViewModels
- **Kotlin Coroutines + Flow** for reactive state management
- **Supabase Kotlin SDK** (`io.github.jan-tennert.supabase`) for auth, database, and storage
- **Ktor** HTTP engine for Supabase SDK
- **Coil** for async image loading from Supabase Storage
- **Material 3** with dynamic color support and dark theme

### Structure

```
app/src/main/java/xyz/vmflow/
  VMflowApp.kt              — Application class
  MainActivity.kt            — Single-activity Compose host
  Navigation.kt              — NavHost with type-safe routes
  models/
    Models.kt                — Data classes matching Supabase schema
  data/
    SupabaseService.kt       — Singleton Supabase client
    AuthRepository.kt        — Auth state as StateFlow
    MachineRepository.kt     — Machine queries + stats aggregation
    TrayRepository.kt        — Tray CRUD operations
    RefillRepository.kt      — Refill wizard data operations
    SlotChange.kt            — Slot change maths (pack needs, fill plan, leftovers)
    SlotChangeRepository.kt  — Slot change requests (load, queue, apply)
    WarehouseRepository.kt   — Warehouse stock queries
    ProductRepository.kt     — Product CRUD, barcodes, image upload
    ProductEditLogic.kt      — Product sheet helpers (price, barcode format, photo size)
    PurchaseOrderRepository.kt — Order list, purchase orders, expected deliveries
    WhatsAppRepository.kt    — Chats: queries, realtime, sending, media
    WhatsAppLogic.kt         — Chat rules shared with web and iOS (24 h window, status, newer reply)
    WhatsAppSender.kt        — Queue of outgoing messages
    ChatStore.kt             — Drafts and unsent messages on the device (never backed up)
    WhatsAppPresence.kt      — Who has a chat open or is typing
    AccountGuard.kt          — Wipes chat data on sign-out and on a server or account change
    InboxRepository.kt       — Reports and product wishes
    NotificationSettings.kt  — Event × channel matrix
    OrderSuggestion.kt       — Order suggestion (port of the web's orderSuggestion.ts)
  push/                      — FCM setup, channels, what a tap opens
  ui/
    auth/                    — Login, Register screens
    dashboard/               — Dashboard, KPI cards
    machines/                — Machine list, detail, cards
    trays/                   — Tray list, edit dialog, rows
    refill/                  — Wizard: packing, refill, summary, change notes
    products/                — Product list, edit sheet, camera / gallery photo
    inbox/                   — Reports, WhatsApp chat list and chat
    settings/                — Notification settings
    components/              — Reusable: StatusChip, StockBar, ProductImage
    theme/                   — Material 3 colors, typography, theme
```

## Data Flow

1. `AuthRepository` manages session state via `StateFlow`
2. On login, the app fetches the organization via `get-my-organization` edge function
3. Repositories query Supabase tables using the Kotlin SDK
4. Product images load from Supabase Storage (`product-images` bucket) via Coil
5. All prices are in EUR (not cents), matching the backend schema

## Dependencies

| Library | Purpose |
|---------|---------|
| Jetpack Compose + Material 3 | UI framework |
| Supabase Kotlin SDK | Backend communication |
| Ktor | HTTP engine |
| Coil | Image loading |
| Firebase Messaging | Push notifications |
| Media3 | Voice messages and videos |
| kotlinx-serialization | JSON parsing |
| kotlinx-datetime | Date/time handling |
