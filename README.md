# Smart Attendance System

A complete Flutter + Supabase mobile and web attendance management application with dual role-based portals for **Teachers** and **Students**, featuring **10-second rotating dynamic QR codes** and **BLE proximity verification**.

## Features

  - **Authentication & Role Guards (`go_router` + Supabase Auth)**
    - Role-specific Sign In (Teacher / Student) with strict server-side role checks and role-mismatch detection
    - **Teacher Email OTP Sign-In** (`login_otps`, `login_password_attempts`, `login-start`, `login-verify`, `login-resend` via Brevo): Teachers enter email + password, verify a salted-SHA256 6-digit OTP emailed for 5 minutes (5-attempt max, 60s resend cooldown, 5 OTPs/hour limit, 15-min lockout on 5 wrong passwords), and persist session cleanly without re-prompting on app restart.
    - **Student Direct Sign-In**: Students sign in with email + password only (`requires_otp: false`), with zero OTP step.
    - Sign Up with automatic profile creation (`profiles` table via `auth.users` trigger) and password reset via email
  - **Student-Only Attendance Face Verification (`camera`, `google_mlkit_face_detection`, `tflite_flutter`, `pgvector`)**

## Student Attendance Face Verification

> Teachers use email + password only and have no face enrollment, verification, or settings anywhere in the app. Face verification runs exclusively for students when tapping **Mark Attendance** (before BLE proximity check and QR/manual code submission).

### Bundled Model & License
- **Model**: `assets/models/mobile_facenet.tflite` — **Qualcomm MobileFaceNet** (`[1, 3, 112, 112]` NCHW RGB `[0.0, 1.0]` input -> L2-normalized `128`-dim embedding).
- **License**: **Apache-2.0** (sourced from OpenWallet Foundation `multipaz`).

### Threshold Constants (`AppConstants` & Edge Functions)
- **Match Cosine Similarity Threshold**: `0.60` (`AppConstants.faceMatchCosineThreshold` / `FACE_MATCH_THRESHOLD` env default `0.60`)
- **Enrollment Consistency Threshold**: `0.65` (`AppConstants.faceEnrollConsistencyThreshold` / `FACE_ENROLL_CONSISTENCY_THRESHOLD` env default `0.65`)
- **Lockout Policy**: `5` consecutive failed verification attempts lock face verification for `15` minutes (`HTTP 429 rate_limited`)
- **Verification Window**: Single-use `5`-minute `face_verifications` pass consumed by `mark_attendance`

### Student Attendance Flow & On-Device Pipeline
1. **Mark Attendance Tap**:
   - Checks if the student has enrolled face data (`has_face_enrolled()`).
   - **If not enrolled yet**: Shows consent text (explaining numeric embeddings only, attendance-only use, and anytime deletion in Profile), then captures **3 pose embeddings** (`front`, `left`, `right`) via `face-enroll`, and immediately continues into verification.
   - **If enrolled**: Proceeds straight to verification.
2. **Blink Verification (`face-verify`)**:
   - Enforces one complete **blink** (`open -> closed -> open` via ML Kit eye-open probabilities), then silently captures up to 3 quick frames, averages and L2-normalizes the embedding off the UI thread (`Isolate.run` + `IsolateInterpreter`), and verifies on the server.
   - On match, Supabase records a single-use 5-minute row in `face_verifications`.
3. **Attendance Check (`mark_attendance`)**:
   - Student proceeds to the existing **BLE proximity check -> rotating QR scanner / 6-digit code**.
   - `mark_attendance` validates the rotating token/BLE proof AND requires an unused, unexpired `face_verifications` row for `auth.uid()` (marking it `used = true` on success, or returning `face_required` to send the student back to face verification).
4. **Privacy Deletion (`face-delete`)**:
   - Student Profile displays a **Delete my face data** button that deletes all stored `face_embeddings` and active `face_verifications`.

### Supabase Tables & Edge Functions
- **Migrations**:
  - `20261205000005_face_auth_pgvector.sql`: enables `vector` (`pgvector`), creates `face_embeddings` (zero client RLS policies), and `match_face_embedding(uuid, vector(128))`.
  - `20261206000001_student_only_face_verification.sql`: removes any teacher `face_embeddings`, renames `face_login_attempts` -> `face_verify_attempts`, creates `face_verifications` (`5`-minute single-use passes, zero client RLS policies), restricts `has_face_enrolled()` to students, and updates `mark_attendance` to enforce & consume `face_verifications`.
  - `20261206000002_teacher_login_otps.sql`: creates `login_otps` (salted SHA-256 OTP hashes, 5-min TTL, 5 max attempts, single-use) and `login_password_attempts` (15-min lockout after 5 bad passwords), both with RLS enabled and zero client policies.
- **Edge Functions** (`supabase/functions/`):
  - **Teacher OTP**: `login-start` (verifies password via throwaway anon client, checks real `profiles.role`, emails teacher OTP via Brevo using `BREVO_API_KEY` + `OTP_SENDER_EMAIL` or returns `magiclink` token for students), `login-verify` (constant-time SHA-256 comparison -> `magiclink` `token_hash`), `login-resend` (60s cooldown, max 5/hour, invalidates older OTPs).
  - **Student Face**: `face-enroll` (student-only JWT, 3 pose samples), `face-verify` (student-only JWT, single averaged embedding, lockout + 5-min verification record), `face-delete` (JWT delete).

### Testing Face Attendance on a Real Phone
1. Run `flutter run` on an Android (API 23+, arm64) or iOS (15+) phone.
2. Sign in as a **Teacher** -> confirm no face option exists in Profile or **Start Attendance** (QR + BLE session starts immediately).
3. Sign in as a **Student** -> tap **Scan QR / Enter Code** -> accept face consent -> capture `straight`, `slight left`, `slight right` -> blink once to verify -> pass BLE check & scan QR to mark attendance.
4. Open **Profile -> Delete my face data** to delete embeddings and confirm the next **Mark Attendance** tap triggers enrollment again.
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
