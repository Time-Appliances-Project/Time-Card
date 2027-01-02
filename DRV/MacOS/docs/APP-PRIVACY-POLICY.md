# Time Card Studio privacy policy

This policy covers Time Card Studio on iPhone, iPad and Mac, including
the Mac driver. No account is required. The app has no advertising,
cross-app tracking, usage analytics or custom crash upload service.

## Time Stick

The optional Time Stick workspace controls a directly connected device.
It saves measured sessions automatically in app storage. These can include
device identifiers, received serial data and timing measurements. Profiles,
PPS captures, installation records and verified firmware can also be stored
locally. Review exported files before sharing. The optional flashlight
output uses the torch, not photos or video.

Firmware requests go to api.ispcs.app and can include model, chip, hardware
revision, compatibility and release information. The iPhone and iPad App Store
version has no ISPCS account sign-in, leaderboard or hardware request forms.
Local simulation does not require an account or an internet connection.

In desktop and earlier test builds that include ISPCS community features,
sign-in is optional. ISPCS receives your sign-in details when you sign in. Studio keeps
the account session in memory. Submitting an entry shares the chosen name,
settings and results with conference attendees. Device requests share the
submitted contact and delivery details with organizers and authorized ASIX
staff. Each submission requires consent. See [ISPCS privacy](https://api.ispcs.app/privacy).

## iPhone and iPad

Demo clocks and Servo lab use simulated data. Logbook processes imported
CSV files and packet captures on the device. Saved traces and packet
summaries stay in the app's Documents folder and may be included in
device backups according to your settings. Touch and hold a saved trace
in Logbook to delete it. Deleting a trace leaves the original file and
any copies you have shared in place.

In **3D & IMU**, **This iPhone** or **This iPad** uses the device's
motion sensors to display the model and readings. Without a gateway,
**This iPhone** is the default on iPhone. The app does not save or
transmit device motion readings. Sampling stops when you pause, switch
sources, leave the motion view or put the app in the background.

While Connect is open, the app listens on Wi-Fi for Time Card discovery
notices. The Windows helper sends its private IP address and a protocol
identifier to configured devices. Notices contain no access token or
measurements. Selecting Paste uses the pairing code on your clipboard.

Live monitoring is optional. When you pair a PC or gateway, the app verifies
its certificate and sends authenticated requests over HTTPS to that
gateway. The gateway can see your network address and receives the access
token. The app displays the returned clock, host, receiver and optional
Time Card sensor readings. A direct Windows connection can request satellite
directions and signal strengths in GNSS, board measurements in Sensors,
read-only ART oscillator status from the primary or a configured second card,
and an optional SA53 status snapshot after confirmation. These views do not use
the phone's location. The helper does not send the oscillator serial number
or raw serial traffic to the app. If enabled on the host, a second ART
card can supply its own timing, sky and board readings. The selected
card's service ID is visible in Connect. For troubleshooting the host
operator can temporarily enable local response counts, last reply times,
peak satellite counts and ART status availability.
These requests and readings do not go to the app developer. Use a gateway
you trust. Its operator controls access and any logging on that host.

The app saves the pairing code in this device's Keychain and can reconnect
on launch. Polling pauses in the background. Switching to Demo stops the
connection but retains the saved code. Use **Connect** and **Forget pairing**
to remove it. Rotate the code on the gateway to revoke access for all
devices using that code. Never share the code with support.

## Mac hardware and local files

Time Card Studio reads information from Time Card hardware, attached
GNSS receivers, atomic clocks, motion sensors and serial devices to provide
the functions you use. This may include precise GNSS coordinates, device serial
numbers, timing measurements, sensor readings and the contents of serial
messages. The app processes this information on your Mac.

The Mac app does not automatically send your hardware readings or imported files to
the developer or a remote service.

### Mac settings and files

The app saves preferences and configuration profiles locally. In the App Store
configuration, its private settings and profile library reside in the app's
sandbox. Receiver captures and diagnostic records remain in the running app
unless you export them. Exported files persist at the destination you choose.

You can review and remove profiles through the profile library, change relevant
preferences in the app and remove exported files using Finder. Removing the
app does not necessarily remove previously exported files or all stored settings.

## Exports and support

Exports and support bundles are created only when you choose to save them.
Creating a support bundle does not upload it. Before sharing a file, inspect
it for precise location, hardware identifiers, private serial messages and
other information you do not want to disclose.

If you save to a cloud-synchronized folder or share a file through another
service, that service handles it under its own policies and your settings.
A public issue tracker is not a private support channel.

If you email support, the recipient receives your email address, message and
any attachments you choose to send so that your request can be addressed.
This is a separate, voluntary communication, not automatic data collection
by the app. Email providers process those communications under their own
policies. Do not send credentials or unrelated personal information.

## macOS and this website

macOS controls driver approval, sandbox access, system logs, backups and any
operating-system crash reporting. These services are governed by your system
settings and Apple's applicable policies. The app's own driver records limited
startup and error messages in the local macOS system log.

This policy and the support page are hosted on GitHub. Visiting GitHub is
subject to [GitHub's privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement).
The app does not send its hardware data to GitHub automatically.

## Contact and updates

For support, privacy questions, or requests concerning information you have
chosen to send, contact Ahmad Byagowi at
[ahmadexp@gmail.com](mailto:ahmadexp@gmail.com).

This policy will be updated when the app's data practices change. For help
using the app, see [Time Card Studio support](APP-SUPPORT.md).
