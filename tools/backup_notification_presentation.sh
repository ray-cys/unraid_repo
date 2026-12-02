# Presentation only. Never infer physical power state or change shutdown policy.
backup_shutdown_text() {
    case "$1" in
      offline_observed) printf '%s' 'Shutdown requested; ISS became unreachable. Physical power state is unverified.';;
      deferred) printf '%s' 'ISS kept online for pending backup work; shutdown will be reconsidered.';;
      requested_still_reachable) printf '%s' 'Shutdown requested, but ISS still responds; review remote shutdown.';;
      requested_observation_disabled|requested) printf '%s' 'Shutdown requested; offline state has not been verified.';;
      failed_or_unconfirmed) printf '%s' 'Shutdown failed or its outcome is unconfirmed; backup data retained.';;
      not_requested) printf '%s' 'Shutdown was not requested.';;
      skipped) printf '%s' 'ISS kept online; shutdown was skipped.';;
      *) printf 'Shutdown outcome: %s; physical power state is unverified.' "$1";;
    esac
}
