module neomys

// debug_log prints a Neomys diagnostic line to stdout.
pub fn debug_log(message string) {
	println('Neomys: ${message}')
}

// trace_log prints a per-frame Neomys diagnostic line in debug builds only. Release and mobile
// builds call it at frame rate, so it must not reach stdout/logcat there.
pub fn trace_log(message string) {
	$if debug {
		debug_log(message)
	}
}
