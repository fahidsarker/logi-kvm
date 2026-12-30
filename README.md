# logi-kvm

Move your Logitech mouse **and** keyboard between two Macs with one click.

Logitech's Easy-Switch moves one device at a time: a button under the mouse, then a key on the keyboard. logi-kvm moves both together when you click a mouse button or press a shortcut, and shows a short animation so you can see where they went.

| Arriving | Leaving |
|:---:|:---:|
| ![A blue card reading "Mouse and keyboard are here"](docs/arriving.png) | ![An orange card reading "Mouse and keyboard moved"](docs/leaving.png) |

- No extra hardware, and nothing is sent over the network. The Macs don't need to be on the same Wi-Fi.
- Talks to the devices directly over Bluetooth.
- Retries if a device doesn't move the first time.
- Starts at login.

## Requirements

- Two Macs running macOS 12 or later, Apple silicon or Intel
- A Logitech mouse and keyboard with Easy-Switch, connected over **Bluetooth**. USB receivers (Logi Bolt, Unifying) are not supported.
- Apple's command line tools, to build the app
- [Logi Options+](https://www.logitech.com/en-us/software/logi-options-plus), if you want to switch with a mouse button (recommended). Current versions may need a newer macOS than logi-kvm does. You can also [use a button without it](#without-options).

Tested with the MX Master 3S and MX Keys for Mac. Other Easy-Switch devices that connect over Bluetooth may work too.

## Install

**Do steps 1 to 5 on both Macs.** Each Mac can only send the devices away, so the other one needs logi-kvm to send them back.

### 1. Pair the devices

Use the same slots for the mouse and the keyboard:

| | Easy-Switch slot |
|---|---|
| First Mac | 1 |
| Second Mac | 2 |

logi-kvm switches between slots 1 and 2. From slot 3 it goes to slot 1.

### 2. Install Apple's command line tools

```bash
xcode-select --install
```

Skip this if you already have them or Xcode.

### 3. Download and install logi-kvm

```bash
git clone https://github.com/fahidsarker/logi-kvm.git
cd logi-kvm
./install.sh
```

This builds two small apps, puts them in `~/Applications` and starts them. It doesn't need `sudo`.

### 4. Allow Input Monitoring

Open **System Settings > Privacy & Security > Input Monitoring** and turn on **LogiKVM**. Then go back to the terminal and press Return if the installer is waiting, or run:

```bash
./logi-kvm restart
```

### 5. Choose a mouse button

In Logi Options+, pick a mouse button, set it to **Keyboard shortcut**, and record **Ctrl + Option + Cmd + K**. `F19` works too.

You can also press the shortcut on the keyboard, with or without Options+.

### 6. Check it

```bash
./logi-kvm status
```

You should see both devices, with slots 1 and 2 marked `paired`. Now click the button.

## Commands

Run these from the `logi-kvm` folder.

| Command | What it does |
|---|---|
| `./logi-kvm switch` | Move the mouse and keyboard to the other Mac |
| `./logi-kvm status` | Show the connected devices and their slots |
| `./logi-kvm log` | Show the last 40 log lines |
| `./logi-kvm restart` | Restart both apps |
| `./logi-kvm hide-statusbar-icon` | Hide the menu bar icon. The animations still show. |
| `./logi-kvm show-statusbar-icon` | Show the menu bar icon again |

The menu bar icon shows which devices are on this Mac, and lets you switch, preview the animations, and set whether the other Mac is on your left or right.

## Without Options+

logi-kvm can read a mouse button directly:

```bash
./install.sh square     # the button behind the wheel
```

You can use `square`, `gesture`, `back` or `forward`. The names match the buttons on an MX Master. If Options+ is installed, set that button to do nothing there.

## Update

```bash
git pull
./install.sh
```

If you installed with a button name, use it again here. If the switching app changed, macOS asks for Input Monitoring again. That's expected: the permission belongs to one exact build.

## Uninstall

```bash
./install.sh --uninstall
```

This removes both apps, their settings and the permission. The log stays at `~/Library/Logs/logi-kvm.log`.

## Troubleshooting

**Nothing happens when I click the button.** Run `./logi-kvm log` and click again.

- `Waiting for permission`: do step 4 again. If LogiKVM is already on in the list, remove it with the minus button, run `./logi-kvm restart`, and turn it on when it comes back.
- No `Shortcut received` line: the shortcut isn't reaching logi-kvm. Check the button in Options+.
- `no computer paired on slot`: pair that device with the other Mac on the slot shown.

**The devices moved but won't come back.** Install logi-kvm on the other Mac too. Until then, use the Easy-Switch buttons on the devices.

**The log says `send failed`, but the devices moved.** You can ignore it. The device can disconnect before macOS confirms the message was sent.

**It switches, but there's no animation.** Run `./logi-kvm restart`. If the menu bar icon is visible, try **Preview Arriving** in its menu.

## Privacy

macOS requires Input Monitoring for any app that talks to a mouse or keyboard this way. logi-kvm makes no network connections. Its log records connections, switches and mouse button activity, and never what you type.

## How it works

Logitech devices accept commands in a protocol called HID++. logi-kvm uses it to tell each device to change its Easy-Switch slot, the same thing the button on the device does.

There are two separate apps:

- **LogiKVM** (`Sources/`) listens for the shortcut or button and switches the devices.
- **logi-kvm-visuals** (`Visuals/`) reads LogiKVM's log and draws the animations and menu bar icon. It needs no permissions, so it can change without affecting the switching app.

## License

[MIT](LICENSE)

This is an independent project, not affiliated with or endorsed by Logitech. Logitech, MX Master, MX Keys, Easy-Switch and Logi Options+ are trademarks of Logitech.
