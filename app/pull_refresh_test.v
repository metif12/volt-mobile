// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_pull_refresh_reloads_home_lists() {
	a := App{
		screen: .home
	}
	assert refresh_target(a, 'list_direct') == .home
	assert refresh_target(a, 'list_servers') == .home
	assert refresh_target(a, 'list_channels_4') == .ignore
	assert refresh_target(a, 'transcript_1_0') == .ignore
}

fn test_pull_refresh_ignores_pulls_off_home_or_while_busy() {
	assert refresh_target(App{ screen: .chat }, 'list_direct') == .ignore
	assert refresh_target(App{ screen: .login }, 'list_direct') == .ignore
	assert refresh_target(App{ screen: .home, busy: true }, 'list_direct') == .ignore
}

fn test_pull_refresh_reloads_only_the_open_servers_channels() {
	a := App{
		screen: .home
		server: ServerItem{
			id: 4
		}
	}
	assert refresh_target(a, 'list_channels_4') == .channels
	assert refresh_target(a, 'list_channels_5') == .ignore
	assert refresh_target(a, 'list_channels_') == .ignore
}

fn test_pull_refresh_ignores_pulls_while_the_reload_runs() {
	home := App{
		screen:       .home
		refresh_home: true
	}
	assert refresh_target(home, 'list_direct') == .ignore
	assert refresh_target(home, 'list_servers') == .ignore
	assert list_refreshing(home, 'list_direct')
	assert list_refreshing(home, 'list_servers')
	channels := App{
		screen:           .home
		server:           ServerItem{
			id: 4
		}
		refresh_channels: 4
	}
	assert refresh_target(channels, 'list_channels_4') == .ignore
	assert refresh_target(channels, 'list_direct') == .home
	assert list_refreshing(channels, 'list_channels_4')
	assert !list_refreshing(channels, 'list_channels_5')
	assert !list_refreshing(channels, 'list_direct')
}
