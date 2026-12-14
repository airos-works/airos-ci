#!/bin/sh
# Run in the disposable x86_64 smoke-test guest. Follow the Install button
# through the welcome prompt and README, stopping before any disk operation.
set -eu

wait_for_window() {
	app=$1
	for attempt in $(seq 1 20); do
		if title=$(hey -o "$app" get Title of Window 0 2>/dev/null) \
			&& [ -n "$title" ] && [ "$title" != "${2:-}" ]; then
			echo "$app answered: $title" >&2
			return 0
		fi
		sleep 1
	done
	echo "No responsive window for $app" >&2
	exit 1
}

prompt=application/x-vnd.Haiku-FirstBootPrompt
installer=application/x-vnd.Haiku-Installer
wait_for_window "$prompt"
hey -s "$prompt" inst
wait_for_window "$installer"
readme=$title
hey -s "$installer" agre
wait_for_window "$installer" "$readme"
