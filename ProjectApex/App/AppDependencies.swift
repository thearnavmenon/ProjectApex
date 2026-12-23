// AppDependencies.swift
// ProjectApex — App Layer
//
// Central DI container. Instantiated once at app launch and injected into the
// SwiftUI environment via `.environment(deps)`. All services are created in
// dependency order so each service can receive the services it needs.
//
// Init order:
//   KeychainService → SupabaseClient → HealthKitService
//     → MemoryService → SpeechService → GymFactStore
//     → AIInferenceService → MacroPlanService → SessionPlanService
//     → WriteAheadQueue → TraineeModelLocalStore → TraineeModelUpdateJob
//     → WorkoutSessionManager

import SwiftUI

@Observable
@MainActor
final class AppDependencies {

    // MARK: Services

    let keychainService: KeychainService
    let supabaseClient: SupabaseClient
    /// GoTrue anonymous-auth session owner (#369 slice 1). Additive: sets the
    /// client's JWT; does not repoint resolvedUserId or enable RLS this slice.
    let supabaseAuth: SupabaseAuth
    let healthKitService: HealthKitService
    let memoryService: MemoryService
    let speechService: SpeechService
    let gymFactStore: GymFactStore
    /// Computes gym streak score for AI intensity modulation (P4-E1).
    let gymStreakService: GymStreakService
    private(set) var aiInferenceService: AIInferenceService
    /// FB-008: Generates 12-week macro skeleton (phase structure, no exercises).
    private(set) var macroPlanService: MacroPlanService
    /// FB-008: Generates individual session content on-demand before each workout.
    private(set) var sessionPlanService: SessionPlanService
    /// P3-T10: Multi-turn exercise swap chat service.
    let exerciseSwapService: ExerciseSwapService
    /// Local write-ahead queue for reliable Supabase writes during workouts.
    let writeAheadQueue: WriteAheadQueue
    /// Reachability watcher: flushes `writeAheadQueue` the instant the network
    /// returns, so writes that failed offline retry without waiting for the next
    /// set-log or app foreground. Held for the app's lifetime to keep the
    /// underlying NWPathMonitor alive.
    let networkMonitor: NetworkMonitor
    /// Local SwiftData cache for the trainee model snapshot (Phase 1 / Slice 8).
    let traineeModelLocalStore: TraineeModelLocalStore
    /// WAQ adapter: routes trainee_model_updates items to the Edge Function (Phase 1 / Slice 11).
    let traineeModelUpdateJob: TraineeModelUpdateJob
    /// Producer side: enqueues a trainee_model_updates item per completed session (#135).
    let traineeModelService: TraineeModelService
    /// Pending late-arrival notifications surfaced on the post-session summary (Phase 2 / Slice A3, ADR-0008).
    let lateArrivalNotificationQueue: LateArrivalNotificationQueue
    /// Orchestrates the full set-by-set AI coaching loop during active workout sessions.
    let workoutSessionManager: WorkoutSessionManager
    /// On-phone log of free workouts (any exercise, no programme, no AI).
    let workoutLog = WorkoutLogStore()
    /// #440 — single @Observable owner of live/paused day identity. Views read this
    /// one value (badge / banner / day-detail / calendar) so they cannot disagree.
    /// Polls the session actor at 500ms (live/paused) / 5s (idle). Replaced the former
    /// LiveSessionWatcher, which split the same signal across separate booleans.
    let activeSessionCoordinator: ActiveSessionCoordinator

    // MARK: - Auth (MVP)

    /// Fixed placeholder user ID used throughout the MVP until real auth is wired.
    /// Matches the hardcoded UUID used in WorkoutSessionManager for session creation.
    static let placeholderUserId = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    /// The app's user identity for all Supabase writes and AI calls. As of #369
    /// slice 3 this is the anonymous-auth `auth.uid()` slice 1 persists to
    /// `.supabaseAuthUserId`, read synchronously so this stays a sync property.
    ///
    /// First-launch race: on a fresh install the async anon sign-in may not have
    /// completed the first time this is read, so the resolver falls back to the
    /// `.userId` onboarding mirror and finally the placeholder. That fallback is
    /// safe THIS slice only because RLS is still off (placeholder-keyed reads
    /// work); it goes vestigial once RLS lands (slice 5) + slice 1's readiness
    /// gate guarantees a session before any RLS-gated read. See `UserIdentityResolver`.
    var resolvedUserId: UUID {
        UserIdentityResolver.resolve(keychain: keychainService, placeholder: Self.placeholderUserId)
    }

    /// Awaits the first GoTrue session resolution, then returns the real auth uid
    /// IFF it is not the placeholder. Returns `nil` when auth never resolved
    /// (sign-in failed/timed out) or resolved only to the placeholder — callers
    /// MUST treat nil as "abort this owner-stamped write" and never fall back to
    /// the placeholder, mirroring the guard in `OnboardingView.persistUserIfNeeded`
    /// (`UserIdentityResolver.onboardingUserId`). This is the resolve-before-stamp
    /// surface owned writes adopt — workout-start as of this slice; later slices
    /// migrate the remaining sync `resolvedUserId` sites onto it. Do not define a
    /// second copy.
    ///
    /// Safe from any async context: `awaitFirstResolution` is internally bounded
    /// (signInTimeout ceiling) and never hangs. On a restored session it returns in
    /// microseconds; only a true fresh launch pays the sign-in latency.
    func resolvedOwnerUserId() async -> UUID? {
        _ = await supabaseAuth.awaitFirstResolution()
        return UserIdentityResolver.onboardingUserId(
            keychain: keychainService,
            placeholder: Self.placeholderUserId
        )
    }

    // MARK: Private: Stored Anthropic key for re-init

    private let anthropicKey: String

    /// True when an Anthropic key was resolvable at launch (Keychain or bundled
    /// build-time key). False on a fresh install with no key baked in — drives the
    /// honest "this build needs setup" launch gate (#329 / O-F1) instead of letting
    /// onboarding start and die mid-gym-scan with a raw HTTP error.
    let hasResolvableAIKey: Bool

    /// True when a Supabase anon key was resolvable at launch (Keychain or bundled
    /// build-time key). False on a fresh install with no key baked in (#369 slice 2).
    let hasResolvableSupabaseKey: Bool

    // MARK: Init

    init() {
        // 0. One-shot cleanup: remove the legacy StagnationService +
        // VolumeValidationService + PatternPhaseService UserDefaults keys.
        // The services + keys were deleted in B1 (#86), B2 (#87), and B3 (#88);
        // this prevents stale data from persisting on installs that upgraded
        // across the cutovers. Cheap idempotent ops — removeObject is a no-op
        // when the key is absent.
        UserDefaults.standard.removeObject(forKey: "apex.stagnation_signals")
        UserDefaults.standard.removeObject(forKey: "apex.volume_deficits")
        UserDefaults.standard.removeObject(forKey: "apex.pattern_phase_states")

        // 1. Keychain — source of all API keys
        let keychain = KeychainService.shared
        self.keychainService = keychain

        // 2. Supabase — needs its anon key; URL comes from Config.
        // Precedence (#369 slice 2): existing Keychain value → bundled build-time key
        // (seeded into the Keychain) → nil. A fresh install with a bundled key behaves
        // exactly like a dev install that entered the key via Developer Settings.
        let resolvedSupabaseAnonKey = SupabaseAnonKeyResolver.resolve(
            retrieve: { try? keychain.retrieve(.supabaseAnonKey) },
            store: { try? keychain.store($0, for: .supabaseAnonKey) },
            bundled: { BundledAPIKey.supabaseAnon() }
        )
        self.hasResolvableSupabaseKey = resolvedSupabaseAnonKey != nil
        let supabaseAnonKey = resolvedSupabaseAnonKey ?? ""
        let client = SupabaseClient(supabaseURL: Config.supabaseURL, anonKey: supabaseAnonKey)
        self.supabaseClient = client

        // 2b. Supabase Auth (GoTrue) — #369 slice 1. Additive only: establishes
        // an anonymous session and sets the client's JWT. resolvedUserId is NOT
        // repointed and RLS is still off, so behavior is unchanged this slice.
        // A stored session restores instantly; a fresh launch signs in anonymously
        // in the background and falls back to the anon key on failure/timeout.
        // GoTrue gets its OWN ephemeral URLSession rather than URLSession.shared.
        // The shared session, once the PostgREST path teaches it the host advertises
        // HTTP/3, attempts QUIC for sign-in; on some networks that handshake stalls
        // and the launch sign-in times out with no session (→ placeholder uid →
        // RLS 403 on every owned write). A fresh ephemeral session carries no cached
        // Alt-Svc, so its first request negotiates HTTP/2 over TCP — which the server
        // serves fine. waitsForConnectivity rides out a brief connectivity drop.
        let authSessionConfig = URLSessionConfiguration.ephemeral
        authSessionConfig.waitsForConnectivity = true
        authSessionConfig.timeoutIntervalForRequest = 15
        let auth = SupabaseAuth(
            supabaseURL: Config.supabaseURL,
            anonKey: supabaseAnonKey,
            urlSession: URLSession(configuration: authSessionConfig)
        )
        self.supabaseAuth = auth
        // Wire the refresh/401-retry hooks so authed requests stay valid.
        Task {
            await client.setRefreshHooks(
                refreshIfNeeded: { await auth.validAccessToken() },
                forceRefresh: { await auth.forceRefreshAccessToken() }
            )
            // Resolve the first session (restore-or-sign-in), then set the JWT.
            // Bounded internally so this can never hang. nil → stays on anon key.
            if let session = await auth.awaitFirstResolution() {
                await client.setAuthToken(session.accessToken)
            }
        }

        // 3. HealthKit — no dependencies
        self.healthKitService = HealthKitService()

        // 4. Memory — needs Supabase + OpenAI embedding key + Anthropic key for Haiku tag classification
        let openAIKey = (try? keychain.retrieve(.openAIAPIKey)) ?? ""
        // Read Anthropic key early so MemoryService can use Haiku for tag classification.
        // Precedence (#329): existing Keychain value → bundled build-time key (seeded
        // into the Keychain) → nil. Resolving here, before any service is built, means
        // a fresh install with a bundled key behaves exactly like a dev install.
        let resolvedAnthropicKey = AnthropicKeyResolver.resolve(
            retrieve: { try? keychain.retrieve(.anthropicAPIKey) },
            store: { try? keychain.store($0, for: .anthropicAPIKey) },
            bundled: { BundledAPIKey.anthropic() }
        )
        self.hasResolvableAIKey = resolvedAnthropicKey != nil
        let anthropicKey = resolvedAnthropicKey ?? ""
        self.memoryService = MemoryService(
            supabase: supabaseClient,
            embeddingAPIKey: openAIKey,
            anthropicAPIKey: anthropicKey.isEmpty ? nil : anthropicKey
        )

        // 5. Speech — uses OpenAI Whisper API as low-confidence fallback
        self.speechService = SpeechService(
            whisperAPIKey: openAIKey.isEmpty ? nil : openAIKey
        )

        // 6. GymFactStore — persists user weight corrections
        self.gymFactStore = GymFactStore()

        // 6b. GymStreakService — training consistency for AI intensity modulation (P4-E1)
        self.gymStreakService = GymStreakService(supabase: supabaseClient)

        // 7. AI Inference — needs Anthropic key (sonnet model). Gets a dedicated
        // QUIC-safe URLSession (see makeInferenceURLSession): per-attempt 8s budget
        // with auto-retry under a 30s overall ceiling, so a stalled mid-workout
        // coach call recovers on its own instead of forcing the user to tap retry.
        self.anthropicKey = anthropicKey
        let inferenceService = AIInferenceService(
            provider: AnthropicProvider(apiKey: anthropicKey, urlSession: Self.makeInferenceURLSession())
        )
        self.aiInferenceService = inferenceService

        // 8. MacroPlanService — Sonnet skeleton generation (one-shot at programme start)
        // enableCaching: false — one-shot call, never repeats the same prompt, no cache benefit.
        self.macroPlanService = MacroPlanService(
            provider: AnthropicProvider.forProgramGeneration(apiKey: anthropicKey)
        )

        // 9. WriteAheadQueue — reliable Supabase write queue (P3-T06)
        // Hoisted above SessionPlanService so the trainee-model stack below
        // can be injected into SessionPlanService (B1 / #86).
        let waq = WriteAheadQueue(
            supabase: supabaseClient,
            // #369 slice 5: dead-letter owner-mismatched items at flush instead of
            // burning 5 RLS-403 retries. Reads the already-resolved session (no await
            // on resolution) — nil during the resolution window safely skips the check.
            currentAuthUid: { [auth] in await auth.currentSession?.userId }
        )
        self.writeAheadQueue = waq

        // 9b. NetworkMonitor — flush the WAQ on network restoration. Closes the
        // previously-documented-but-unwired NWPathMonitor trigger: an offline
        // write now retries the moment connectivity returns, not just on the next
        // enqueue or app foreground.
        let netMonitor = NetworkMonitor(onRestore: { [waq] in
            Task { await waq.flush() }
        })
        netMonitor.start()
        self.networkMonitor = netMonitor

        // 10. TraineeModelLocalStore + TraineeModelUpdateJob (Phase 1 / Slices 8 + 11)
        // makeShared() can fail only if SwiftData can't create the container — treat as fatal.
        let tmStore = (try? TraineeModelLocalStore.makeShared()) ?? (try! TraineeModelLocalStore.makeInMemory())
        self.traineeModelLocalStore = tmStore
        let lateArrivalQueue = LateArrivalNotificationQueue.makeShared()
        self.lateArrivalNotificationQueue = lateArrivalQueue
        let tmJob = TraineeModelUpdateJob(
            supabase: supabaseClient,
            store: tmStore,
            notificationQueue: lateArrivalQueue
        )
        self.traineeModelUpdateJob = tmJob
        // Register the handler with the WAQ. Done via Task so the async WAQ actor hop
        // doesn't block the synchronous init. The Task is scheduled immediately and
        // completes before any user interaction can trigger a WAQ flush.
        Task { await tmJob.register(with: waq) }

        // 10b. TraineeModelService — producer side. Enqueues one trainee_model_updates
        // item per completed session; the handler registered above dispatches them.
        let tmService = TraineeModelService(store: tmStore, writeAheadQueue: waq)
        self.traineeModelService = tmService

        // 8c. SessionPlanService — Sonnet per-session generation (called on "Start Workout")
        self.sessionPlanService = SessionPlanService(
            provider: AnthropicProvider(apiKey: anthropicKey, maxTokens: 8000, requestTimeout: 120),
            memoryService: memoryService,
            supabaseClient: supabaseClient,
            traineeModelService: tmService
        )

        // 8d. ExerciseSwapService — mid-session exercise swap chat (P3-T10)
        self.exerciseSwapService = ExerciseSwapService(
            provider: AnthropicProvider(apiKey: anthropicKey, maxTokens: 1024, requestTimeout: 15)
        )

        // 11. WorkoutSessionManager — needs AI inference, HealthKit, Memory, Supabase, GymFactStore, WAQ, streak, trainee model
        //
        // #442 (Q4) — ensure-persist-first seam. Before the manager enqueues the
        // `workout_sessions` row, this guarantees the `programs` parent row exists on
        // the server (the missing-parent case is the 23503 FK-fail → silent
        // dead-letter that loses the workout). Mirrors `backfillCachedProgramIfNeeded`:
        // persist the locally-cached program ONLY when the server genuinely has none
        // under the resolved owner; a server program already present → no write
        // needed; a fetch that throws (offline) → return false so `startSession`
        // surfaces rather than enqueuing a doomed row. Idempotent + best-effort, via
        // the shared resolve-before-stamp helper (`OnboardingProgramPersist`).
        let supabaseForPersist = supabaseClient
        let placeholderId = Self.placeholderUserId
        let ensureProgramPersisted: @Sendable (UUID, UUID) async -> Bool = { _, ownerUserId in
            guard ownerUserId != placeholderId else { return false }
            let serverActiveProgram: ProgramRow?
            do {
                serverActiveProgram = try await supabaseForPersist.fetchActiveProgram(userId: ownerUserId)
            } catch {
                // Couldn't reach the server — surface (do NOT conclude "empty" and
                // do NOT enqueue a session that would FK-fail).
                return false
            }
            // A program already exists server-side → parent row present, no FK risk.
            guard serverActiveProgram == nil else { return true }
            // Server genuinely empty → backfill the locally-cached program (the
            // local cache + persist helper are MainActor-isolated). With no local
            // cache there is nothing this seam can persist; allow the start to
            // proceed (the legacy path) rather than hard-blocking.
            guard let cached = await MainActor.run(body: { Mesocycle.loadFromUserDefaults() }) else { return true }
            return await OnboardingProgramPersist.persistIfOwnerResolved(
                cached,
                owner: ownerUserId,
                client: supabaseForPersist
            )
        }
        let manager = WorkoutSessionManager(
            aiInference: inferenceService,
            healthKit: healthKitService,
            memoryService: memoryService,
            supabase: supabaseClient,
            gymFactStore: gymFactStore,
            writeAheadQueue: waq,
            gymStreakService: gymStreakService,
            traineeModelService: tmService,
            ensureProgramPersisted: ensureProgramPersisted
        )
        self.workoutSessionManager = manager

        // 12. ActiveSessionCoordinator (#440) — single @Observable owner of live/paused
        // day identity (tab badge, paused banner, day-detail live-state, calendar
        // highlight). Starts polling on init for the lifetime of the process.
        self.activeSessionCoordinator = ActiveSessionCoordinator(manager: manager)
    }

    // MARK: - Inference transport

    /// Dedicated URLSession for the set-inference coach (mid-workout `prescribe`
    /// and `prescribeAdaptation` calls). Mirrors the GoTrue auth fix above:
    /// `.ephemeral` carries no cached Alt-Svc, so it negotiates HTTP/2 over TCP
    /// rather than inheriting the stale "try QUIC first" preference that stalls
    /// coach calls on some networks across launches; `waitsForConnectivity` rides
    /// out a brief connectivity drop. The 8s per-request timeout is the per-attempt
    /// budget — a stuck connection fails fast so `AIInferenceService`'s retry loop
    /// opens a fresh one (bounded by the 30s overall ceiling in `prescribe`).
    private static func makeInferenceURLSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 660
        return URLSession(configuration: config)
    }

    // MARK: - Re-initialisation

    /// Replaces AI services with fresh instances using the current Anthropic key.
    /// Call this if the API key changes (e.g. after re-login via Developer Settings).
    func reinitialiseAIInference() {
        aiInferenceService = AIInferenceService(
            provider: AnthropicProvider(apiKey: anthropicKey, urlSession: Self.makeInferenceURLSession())
        )
        macroPlanService = MacroPlanService(
            provider: AnthropicProvider.forProgramGeneration(apiKey: anthropicKey)
        )
        sessionPlanService = SessionPlanService(
            provider: AnthropicProvider(apiKey: anthropicKey, maxTokens: 8000, requestTimeout: 120),
            memoryService: memoryService,
            supabaseClient: supabaseClient,
            traineeModelService: traineeModelService
        )
    }

    // MARK: - Lifecycle

    nonisolated deinit {}
}
