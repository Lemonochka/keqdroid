EAPI=8

inherit desktop xdg

DESCRIPTION="Cross-platform vpn/proxy client based on flutter, xray and mihomo core"
HOMEPAGE="https://github.com/Lemonochka/keqdroid"
SRC_URI="${HOMEPAGE}/releases/download/v${PV}/keqdroid-${PV}-linux-x64.tar.gz"
S="${WORKDIR}/keqdroid"

LICENSE="AGPL-3 GPL-3 MPL-2.0 OFL-1.1"
SLOT="0"
KEYWORDS="-* ~amd64"
IUSE="+tun"
RESTRICT="mirror strip"

BDEPEND="dev-util/patchelf"
RDEPEND="
	app-accessibility/at-spi2-core:2
	dev-libs/glib:2
	media-libs/fontconfig
	media-libs/harfbuzz
	media-libs/libepoxy
	sys-apps/dbus
	sys-libs/glibc
	x11-libs/cairo[glib]
	x11-libs/gdk-pixbuf:2
	x11-libs/gtk+:3[X,wayland]
	x11-libs/libX11
	x11-libs/pango
	tun? (
		app-alternatives/awk
		sys-apps/util-linux[caps]
		sys-auth/polkit
	)
"

QA_PREBUILT="opt/keqdroid/*"

src_prepare() {
	default

	local plugin
	for plugin in lib/*_plugin.so ; do
		patchelf --set-rpath '$ORIGIN' "${plugin}" || die
	done
}

src_install() {
	insinto /opt/keqdroid
	doins -r data lib
	local dat
	for dat in geoip.dat geosite.dat ; do
		if [[ -f "${dat}" ]] ; then
			doins "${dat}"
		fi
	done
	exeinto /opt/keqdroid
	doexe keqdroid mihomo xray
	dosym -r /opt/keqdroid/keqdroid /usr/bin/keqdroid

	local icon=data/flutter_assets/assets/icon.png
	newicon -s 256 "${icon}" keqdroid.png
	newicon -s 256 "${icon}" com.keqdroid.keqdroid.png
	domenu "${FILESDIR}"/*.desktop
}

pkg_postinst() {
	xdg_pkg_postinst
	if use tun ; then
		elog "TUN mode needs CONFIG_TUN=y or m and a running polkit auth agent."
	fi
}
