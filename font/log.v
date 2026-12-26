module font

import neomys

// debug_log forwards font diagnostics to the Neomys logger.
fn debug_log(message string) {
	neomys.debug_log(message)
}
