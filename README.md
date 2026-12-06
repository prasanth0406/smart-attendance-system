# Smart Attendance System

A complete Flutter + Supabase mobile and web attendance management application with dual role-based portals for **Teachers** and **Students**, featuring **10-second rotating dynamic QR codes** and **BLE proximity verification**.

## Features

  - **Authentication & Role Guards (`go_router` + Supabase Auth)**
    - Role-specific Sign In (Teacher / Student) with strict server-side role checks and role-mismatch detection
    - **Automatic Session Timeout (`AppConfig.sessionTimeout`)**: Fixed 5-minute (`Duration(minutes: 5)`, 300 seconds) absolute session timeout starting only after a real session is created (after Teacher password + OTP verification, or Student password login). Persists the deadline epoch ms via `SessionTimeoutService` (`SharedPreferences`) with a 1-second ticker + `WidgetsBindingObserver` resume check and startup expiration enforcement. Displays an `mm:ss` countdown chip overlay (turning warning red in the last 15 seconds), cleanly stops active BLE/camera/scanner/QR/Realtime resources and closes open dialogs before signing out and routing to `/login` with `"Session expired. Please sign in again."`.
    - **Teacher Email OTP Sign-In** (`login_otps`, `login_password_attempts`, `login-start`, `login-verify`, `login-resend` via Brevo): Teachers enter email + password, verify a salted-SHA256 6-digit OTP emailed for 5 minutes (5-attempt max, 60s resend cooldown, 5 OTPs/hour limit, 15-min lockout on 5 wrong passwords), and persist session cleanly without re-prompting on app restart.
    - **Student Direct Sign-In**: Students sign in with email + password only (`requires_otp: false`), with zero OTP step.
    - Sign Up with automatic profile creation (`profiles` table via `auth.users` trigger) and password reset via email
  - **Student-Only Attendance Face Verification (`camera`, `google_mlkit_face_detection`, `tflite_flutter`, `pgvector`)**

## Student Attendance Face Registration & Verification

> Teachers use email + password + email OTP only and have no face registration, verification, or face settings anywhere in the app. Face registration happens exclusively during **Student Create Account** (or on login as **"Complete your registration"** if incomplete).

### Bundled Model & License
- **Model**: `assets/models/mobile_facenet.tflite` — **Qualcomm MobileFaceNet** (`[1, 3, 112, 112]` NCHW RGB `[0.0, 1.0]` input -> L2-normalized `128`-dim embedding).
- **Preprocessing**: Shared identical pipeline in `FaceEmbeddingService` for both registration and verification (upright rotation -> bounding box 1.25x crop + eye-landmark leveling -> 112x112 RGB `[0.0, 1.0]` -> L2-normalized `128`-d vector).
- **License**: **Apache-2.0** (sourced from OpenWallet Foundation `multipaz`).

### Threshold Constants (`AppConstants` & Edge Functions)
- **Match Cosine Similarity Threshold**: `0.60` (`AppConstants.faceMatchCosineThreshold` / `FACE_MATCH_THRESHOLD` env default `0.60`)
- **Enrollment Consistency Threshold**: `0.65` (`AppConstants.faceEnrollConsistencyThreshold` / `FACE_ENROLL_CONSISTENCY_THRESHOLD` env default `0.65`)
- **Lockout Policy**: `5` consecutive failed verification attempts lock face verification for `15` minutes (`HTTP 429 rate_limited`)
- **Verification Window**: Single-use `5`-minute `face_verifications` pass consumed by `mark_attendance`

### Student Face Registration & Attendance Flow
1. **Student Create Account (`face-enroll`)**:
   - Student fills out Create Account (name, email, roll number, password, confirm password) -> taps **Create Student Account** -> account & session are created -> immediately opens the **Face Registration** screen.
   - Displays consent first (numeric embeddings, not photos, used only to verify attendance; contact your institution's administrator to request deletion).
   - Captures **3 pose embeddings** with a **"Step 1 of 3"** progress indicator: `(1)` look straight (`front`), `(2)` turn head slightly left (`left`), `(3)` turn head slightly right (`right`), requiring exactly one centered, well-lit face per step.
   - `face-enroll` validates student JWT (rejects teachers with `403`), checks 128-d vector size and all 3 poses, verifies mean pairwise cosine consistency (`>= 0.65`), and stores 3 rows in `face_embeddings` (`vector(128)`).
   - If the student cancels or closes the app mid-registration, their next password login routes them to **"Complete your registration"** before Student Home, and **Mark Attendance** is blocked until done.
2. **Mark Attendance — 1-Step Face Verification (`face-verify`)**:
   - Tapping **Mark Attendance** runs a **single-step blink check** (`eyes open -> closed -> open` via ML Kit), then silently captures 3 quick frames, averages and L2-normalizes the 128-d embedding off the UI thread (`Isolate.run` + `IsolateInterpreter`), and sends it to `face-verify`.
   - `face-verify` compares on the server against that student's stored `face_embeddings` (`cosine similarity >= 0.60`), never returns embeddings, and writes a single-use 5-minute row in `face_verifications`.
   - If the student has no stored embeddings, `face-verify` returns `face_not_registered` and the app routes them to **"Complete your registration"**.
   - **5** failed verification attempts lock face verification for **15 minutes**.
3. **Attendance Check (`mark_attendance`)**:
   - Student proceeds to **BLE proximity check -> rotating QR scanner / 6-digit code**.
   - `mark_attendance` validates the rotating token/BLE proof AND requires an unused, unexpired `face_verifications` row for `auth.uid()` (marking `used = true` on success, or raising `face_required`).

### Supabase Tables & Edge Functions
- **Tables** (all with RLS enabled and zero client read/write policies):
  - `public.face_embeddings`: `id`, `user_id`, `embedding vector(128)`, `pose` (`front` | `left` | `right`), `model_version` (`mobilefacenet_v1_112_128`), `created_at`.
  - `public.face_verifications`: `id`, `user_id`, `verified_at`, `expires_at` (`+5m`), `used`.
  - `public.face_verify_attempts`: `id`, `user_id`, `ip`, `success`, `created_at`.
- **Migrations**:
  - `20261205000005_face_auth_pgvector.sql`: enables `vector` (`pgvector`), creates `face_embeddings` (zero client RLS policies), and `match_face_embedding(uuid, vector(128))`.
  - `20261206000001_student_only_face_verification.sql`: removes any teacher `face_embeddings`, renames `face_login_attempts` -> `face_verify_attempts`, creates `face_verifications` (`5`-minute single-use passes, zero client RLS policies), restricts `has_face_enrolled()` to students, and updates `mark_attendance` to enforce & consume `face_verifications`.
  - `20261206000002_teacher_login_otps.sql`: creates `login_otps` (salted SHA-256 OTP hashes, 5-min TTL, 5 max attempts, single-use) and `login_password_attempts` (15-min lockout after 5 bad passwords), both with RLS enabled and zero client policies.
- **Edge Functions** (`supabase/functions/`):
  - **Teacher OTP**: `login-start`, `login-verify`, `login-resend` (via Brevo).
  - **Student Face**: `face-enroll` (student-only JWT, 3 distinct pose samples), `face-verify` (student-only JWT, single averaged embedding, `face_not_registered` when missing, 5-attempt/15-min lockout + 5-min verification record).

### Testing Face Registration & Attendance on a Real Phone
1. Run `flutter run` on an Android (API 23+, arm64) or iOS (15+) phone.
2. Sign up / sign in as a **Teacher** -> confirm no face step exists during signup, Profile, or **Start Attendance**.
3. Sign up as a new **Student** -> tap **Create Student Account** -> accept face consent -> complete `Step 1 of 3` (straight), `Step 2 of 3` (slight left), `Step 3 of 3` (slight right) -> confirm routing to **Student Home**.
4. Test incomplete registration: create another student, tap **Cancel** on consent (or force-close mid-capture), sign back in with password -> confirm routing to **"Complete your registration"** before Student Home.
5. On Student Home, tap **Scan QR / Enter Code** -> blink once -> wait for verification -> pass BLE check & scan QR to mark attendance.
- **Dynamic 10-Second Rotating QR & Fallback Code**
  - Server-side HMAC-SHA256 secrets stored in `session_secrets` (zero direct RLS table access)
  - QR rotates every 10 seconds (`{"s": session_id, "t": token}`) aligned to the server's 10-second slot boundary with early prefetch and a 10-second grace window (`slot` and `slot - 1`) for network lag
  - Rotating 6-digit numeric fallback code derived from the same server HMAC
- **Bluetooth Low Energy (BLE) Proximity Verification**
  - Teacher phone advertises a per-session `ble_uuid` as a BLE peripheral (`flutter_ble_peripheral`) with `wakelock_plus` keeping the screen awake while advertising
  - Toggleable **"Require Bluetooth proximity"** switch (default ON) when starting a session, with hardware support detection
  - Student phone scans via `flutter_blue_plus` for the session's `ble_uuid` with `RSSI >= -92 dBm` before unlocking the QR scanner and manual code entry, and performs a fresh quick BLE scan right before calling `mark_attendance`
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
  - Casual remote sharing: Students must be physically within Bluetooth range (`RSSI >= -92 dBm`) of the teacher's device before the scanner unlocks and right before submitting attendance, AND must be enrolled in the class.
- **What BLE proof cannot cryptographically guarantee**:
  - Client-side BLE proximity detection runs on the student's phone (`flutter_blue_plus`). A determined attacker with a rooted/jailbroken device or modified client could forge `p_ble_proof` or relay BLE packets over a network bridge because standard BLE advertising cannot perform per-student asymmetric challenge-response without GATT connections.
  - Together, **server-side HMAC rotating QR + BLE proximity check + class enrollment + duplicate prevention** raise the bar substantially against casual proxy attendance.

## Testing BLE (Requires Two Real Phones)

> **Important**: Android/iOS emulators and desktop/web browsers **cannot** perform real BLE peripheral advertising and central scanning. **Two physical Android/iOS phones** (one Teacher device with BLE advertising support, one Student device with Bluetooth + Location enabled) are required to test the BLE proximity flow end to end.
>
> When testing on a single phone, emulator, or Chrome, turn off the **"Require Bluetooth proximity"** toggle on the Start Attendance screen—students will skip the BLE check and immediately verify using the 10-second rotating QR or rotating 6-digit code.

## Class Schedule, Local Reminders, Attendance Math & Exports

### 1. Class Schedule & Grading Settings (`20261206000003_class_schedule_and_attendance_math.sql`)
- `public.classes` includes:
  - `days_of_week integer[]` (`1 = Mon .. 7 = Sun`)
  - `start_time time`, `end_time time` (`end_time > start_time`), `timezone text` (default `'Asia/Kolkata'`)
  - `attendance_max_marks numeric(6,2)` (optional; `null` hides marks)
  - `late_counts_as numeric(3,2)` (default `1.00`, tunable from `0.00` to `1.00` per class)
- Teachers set days, start/end times, and optional max marks when creating a class, and can edit schedule, max marks, and `late_counts_as` anytime in **Class Settings** (`ClassSettingsScreen`, with live `"Example: 80% attendance = X / max marks"` preview).

### 2. Student-Only Local Class Reminders (`ReminderService`)
- Enrolled students receive two local notifications before each scheduled class: **15 minutes** before and **10 minutes** before (`"<Class> class starts in 15 minutes (<Time>, <Subject>)"` and `"in 10 minutes"`).
- Uses `flutter_local_notifications`, `timezone`, and `flutter_timezone` with `zonedSchedule` (`exactAllowWhileIdle` on Android, with inexact fallback if exact alarms are denied) over the next **14 days** (capped at the nearest **60** pending notifications on iOS due to Apple's 64-notification limit).
- Re-syncs on app open, resume, joining a class, and Supabase Realtime changes on `classes` and `enrollments`; cancels stale alarms when a class is dropped, deleted, or rescheduled.
- **Survives 5-minute auto logout**: reminders are keyed to the signed-in user ID and are NOT cancelled by inactivity/manual sign-out unless a different user signs in or notifications are disabled in **Profile -> Class reminders** (default ON; one-time blocked-notification notice offers **Open Settings**). Teachers do not receive reminders.
- **Important honest limitations**:
  - **Server push (FCM) is not included** in this app; all reminders are scheduled locally on the student's device while they have synced schedules.
  - On devices with aggressive background battery/autostart restrictions (**Xiaomi/MIUI, Oppo/ColorOS, Vivo/FuntouchOS, Realme, OnePlus, Huawei**), scheduled local notifications or exact alarms may be delayed or killed by the OS if battery optimization / autostart is not exempted manually by the user.

### 3. Finalization, Formulas & Timezone Rules
- `finalize_session(p_session_id)` marks `is_active = false`, sets `finalized_at = now()`, and inserts `'absent'` rows into `attendance_records` for enrolled students with no record without overwriting existing rows.
- Expired sessions are finalized automatically every minute via **`pg_cron`** (`finalize-expired-attendance-sessions`) and lazily inside dashboard/sheet/student RPCs (`get_teacher_dashboard`, `get_class_attendance_sheet`, `get_my_class_attendance`, `get_my_classes_attendance`).
- Sessions are only counted for a student if `attendance_sessions.starts_at >= enrollments.joined_at`. All "today" and date boundaries evaluate in each class's timezone (default `Asia/Kolkata`).
- **Percentage**: `ROUND(((present + late * late_counts_as) / total_counted_sessions) * 100, 2)`
- **Marks**: `ROUND((percentage / 100) * attendance_max_marks, 2)` (`null` when max marks are unset)

### 4. Excel & CSV Exports (`ExportService`)
- **Per-Class Export** (Class Detail -> **Sheet** -> **Download Excel** / **Download CSV**): generates `ClassName_Attendance_YYYY-MM-DD.xlsx` (or `.csv`) off the UI thread via `Isolate.run` and opens the system share sheet (`share_plus`). Includes class header rows (Class Name, Subject, Teacher, Date Range, Generated On), `Roll No`, `Student Name`, per-session `P`/`L`/`A`/`-` columns, `Present`, `Late`, `Absent`, `Total Sessions`, formatted `Attendance %`, and `Marks`, with `< 75%` rows highlighted in red.
- **All-Classes Summary Export** (Teacher Dashboard export icon): generates a consolidated Excel workbook (one row per class per student) with the same totals and `< 75%` highlighting.

### 5. Testing Schedule, Reminders & Exports on Real Phones
1. **Teacher**: Create a class selecting specific days, start/end times, and optional `Attendance marks (out of)` (e.g. `5`). Open the class -> **Settings** to tune `Late counts as` and verify the `80%` marks preview updates live.
2. **Student Reminders**: Join that class on a physical Android (13+) or iOS phone, grant notification (and exact alarm) permissions, check **Profile -> Class reminders** is ON, then either wait out the 5-minute auto-logout or force-close and verify scheduled alerts still fire 15 and 10 minutes before start time.
3. **Finalization & Student Marks**: Start and end a session (or let it expire past its window), confirm absent students receive `'absent'` rows, and check **Student Home / My Classes / Class Detail** for `"Attendance marks: X / Y"` and the calculation breakdown.
4. **Exports**: Open Teacher **Class Detail -> Sheet**, tap **Download Excel** and **Download CSV** (and Dashboard export icon for all classes), and open the shared file in Excel / Google Sheets / Files.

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
