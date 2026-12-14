## Installation

Add the overlay with `app-eselect/eselect-repository`.

```bash
sudo eselect repository add keqdroid zipfile https://github.com/Lemonochka/keqdroid/archive/refs/heads/gentoo.zip
sudo emaint sync -r keqdroid
```

On stable amd64, add `net-vpn/keqdroid-bin ~amd64` to `/etc/portage/package.accept_keywords`.

For the connection mode, add one of the following lines to `/etc/portage/package.use`. 

| Mode                    | `package.use`               |
| ----------------------- | --------------------------- |
| Proxy and TUN (default) | `sys-apps/util-linux caps`  |
| Proxy only              | `net-vpn/keqdroid-bin -tun` |

Then install it via:

```bash
sudo emerge --ask --verbose net-vpn/keqdroid-bin
```

## TUN mode

The `tun` USE flag is enabled by default. It pulls in polkit and requires `util-linux` with `caps`, which provides `setpriv` for Passwordless TUN. 

## Updates

Portage syncs the overlay with the other repositories. To update keqdroid separately, run

```bash
sudo emaint sync -r keqdroid
sudo emerge --ask --update net-vpn/keqdroid-bin
```