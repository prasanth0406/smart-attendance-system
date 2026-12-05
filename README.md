# Smart Attendance System

A complete Flutter + Supabase mobile and web attendance management application with dual role-based portals for **Teachers** and **Students**, featuring **10-second rotating dynamic QR codes** and **BLE proximity verification**.

## Features

- **Authentication & Role Guards (`go_router` + Supabase Auth)**
  - Role-specific Sign In (Teacher / Student) with strict role mismatch detection
  - Sign Up with automatic profile creation (`profiles` table via `auth.users` trigger)
  - Password reset via email, persistent session auto-login, and logout
- **Dynamic 10-Second Rotating QR & Fallback Code**
  - Server-side HMAC-SHA256 secrets stored in `session_secrets` (zero direct RLS table access)
  - QR rotates every 10 seconds (`{"s": session_id, "t": token}`) aligned to the server's 10-second slot boundary with early prefetch and a 10-second grace window (`slot` and `slot - 1`) for network lag
  - Rotating 6-digit numeric fallback code derived from the same server HMAC
- **Bluetooth Low Energy (BLE) Proximity Verification**
  - Teacher phone advertises a per-session `ble_uuid` as a BLE peripheral (`flutter_ble_peripheral`) with `wakelock_plus` keeping the screen awake while advertising
  - Toggleable **"Require Bluetooth proximity"** switch (default ON) when starting a session, with hardware support detection
  - Student phone scans via `flutter_blue_plus` for the session's `ble_uuid` with `RSSI >= -85 dBm` before unlocking the QR scanner and manual code entry, and performs a fresh quick BLE scan right before calling `mark_attendance`
- **Teacher Portal**
  - **Dashboard**: Total classes, total students, today's sessions, live active sessions, and quick Start Attendance launch
  - **Classes**: Create classes with auto-generated unique 6-character join codes, copy codes, view enrolled students, and delete classes
  - **Live Attendance Session**: Rotating QR + rotating 6-digit code, 10s countdown bar, BLE broadcast status, realtime student check-in list via Supabase Realtime, and End Session finalization
  - **Manual Edit & Reports**: Per-student attendance percentages with `< 75%` low-attendance alert highlighting, date-wise session history, and manual status overrides (`present` / `late` / `absent`)
- **Student Portal**
  - **Home**: Overall attendance circular progress indicator, Present/Late/Absent breakdown, and live active sessions
  - **My Classes**: Join classes using a 6-character class code and track per-class attendance percentage
  - **Mark Attendance**: BLE proximity verification step -> `mobile_scanner` QR scan or rotating 6-digit code entry -> animated confirmation
  - **History**: Filter attendance records by class and status (`Present`, `Late`, `Absent`)

## Security & BLE Proximity Limitations

What **BLE proximity + rotating QR** guarantees and what it does **not**:
- **What it mitigates**:
  - Screenshot / photo forwarding: QR tokens and 6-digit codes expire after 10–20 seconds (`slot` + 1-slot grace).
  - Casual remote sharing: Students must be physically within Bluetooth range (`RSSI >= -85 dBm`) of the teacher's device before the scanner unlocks and right before submitting attendance, AND must be enrolled in the class.
- **What BLE proof cannot cryptographically guarantee**:
  - Client-side BLE proximity detection runs on the student's phone (`flutter_blue_plus`). A determined attacker with a rooted/jailbroken device or modified client could forge `p_ble_proof` or relay BLE packets over a network bridge because standard BLE advertising cannot perform per-student asymmetric challenge-response without GATT connections.
  - Together, **server-side HMAC rotating QR + BLE proximity check + class enrollment + duplicate prevention** raise the bar substantially against casual proxy attendance.

## Testing BLE (Requires Two Real Phones)

> **Important**: Android/iOS emulators and desktop/web browsers **cannot** perform real BLE peripheral advertising and central scanning. **Two physical Android/iOS phones** (one Teacher device with BLE advertising support, one Student device with Bluetooth + Location enabled) are required to test the BLE proximity flow end to end.
>
> When testing on a single phone, emulator, or Chrome, turn off the **"Require Bluetooth proximity"** toggle on the Start Attendance screen—students will skip the BLE check and immediately verify using the 10-second rotating QR or rotating 6-digit code.

## Folder Structure

```text
smart_attendance_system/
├── lib/
│   ├── core/
│   │   ├── constants/      # App, rotating interval & BLE RSSI constants
│   │   ├── network/        # IPv4-first + DNS-over-HTTPS resilient HTTP client
│   │   ├── router/         # GoRouter setup & role guards
│   │   ├── theme/          # Material 3 light & dark themes
│   │   └── utils/          # Slot/BLE helpers, QR JSON parser, error formatting
│   ├── models/             # UserProfile, Classroom, Enrollment, Session, QrTokenData, Record, Reports
│   ├── providers/          # AuthProvider, TeacherProvider, StudentProvider
│   ├── screens/
│   │   ├── auth/           # SplashScreen, LoginScreen, SignUpScreen
│   │   ├── teacher/        # Dashboard, Classes, ClassDetail, StartAttendance, SessionDetail, Reports
│   │   └── student/        # Home, MyClasses, MarkAttendance, History
│   ├── services/           # AuthService, AttendanceService, BleService
│   ├── widgets/            # StatusBadge, StatCard, EmptyState, LoadingSkeletonList, ProfileTab
│   └── main.dart
├── supabase/
│   └── migrations/
│       ├── 20261205000001_initial_schema.sql
│       ├── 20261205000002_server_clock_rpcs.sql
│       └── 20261205000003_dynamic_qr_and_ble.sql
├── test/
│   └── widget_test.dart
├── .env.example
└── pubspec.yaml
```

## Setup & Run

1. Copy `.env.example` to `.env` and set your Supabase Project URL and Publishable/Anon key (never use the `service_role` key in client config):
   ```env
   SUPABASE_URL=https://your-project-ref.supabase.co
   SUPABASE_ANON_KEY=your-supabase-publishable-or-anon-key
   ```
2. Install dependencies:
   ```bash
   flutter pub get
   ```
3. Run static analysis and unit/widget tests:
   ```bash
   flutter analyze
   flutter test
   ```
4. Run on a connected physical phone:
   ```bash
   flutter run
   ```
