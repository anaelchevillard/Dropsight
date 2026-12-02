import AbletonLink
#if canImport(QuartzCore)
import QuartzCore
#endif
import ShowCore

/// Ableton Link session (rekordbox in Performance mode with LINK on, Serato, Ableton…): the exact tempo, beat and "1" of
/// the bar from the DJ software, over the local network or on this Mac. The app only listens: it never sets the tempo.
final class LinkClock {
    private let link = abl_link_create(120)
    private let session = abl_link_create_session_state()

    init() { abl_link_enable(link, true) }
    deinit {
        abl_link_enable(link, false)
        abl_link_destroy_session_state(session)
        abl_link_destroy(link)
    }

    var peers: Int { Int(abl_link_num_peers(link)) }

    /// The Link beat grid at host time `host` (CACurrentMediaTime seconds), placed at analyzer time `t`;
    /// nil without another Link app on the session.
    func grid(host: Double, analyzerTime t: Double) -> BeatGrid? {
        guard peers > 0 else { return nil }
        abl_link_capture_app_session_state(link, session)
        // Link's clock and CACurrentMediaTime both count mach time; the offset is measured anyway
        let micros = abl_link_clock_micros(link) + Int64((host - CACurrentMediaTime()) * 1e6)
        let bpm = abl_link_tempo(session), p = 60 / bpm
        let beat = abl_link_beat_at_time(session, micros, 4), phase = abl_link_phase_at_time(session, micros, 4)
        return BeatGrid(period: p, beat: t - (beat - beat.rounded(.down)) * p, downbeat: t - phase * p)
    }
}
