# NOTORYX PRO privacy policy

NOTORYX PRO is a client for LoRa mesh radios (MeshCore and Meshtastic). It has no accounts. Its developer receives data only if you turn on an optional feature that says so below: Community moderation (when you send a report or appeal) or Network stats sharing. Both are off until you turn them on. It contains no advertising or crash-reporting SDK and no analytics about how you use the app.

## Stored on your phone
Messages, contacts, channels, node details, telemetry, saved places and settings are kept in the app's private storage. Photos you pick for a node or as a background are copied there too. The app opts out of Android's cloud backup, so this data isn't copied to Google backup. You can choose to encrypt saved messages; the key stays on your phone, and if it is lost the messages can't be recovered.

## What leaves your phone, and when
- **Over your radio:** messages, node information and any position you choose to share are sent over the air through your radio. Other mesh users and anyone listening can receive them. Channels and direct messages are protected only as far as the mesh protocol and your channel settings provide.
- **Map tiles:** when you view the map, the app downloads tiles from OpenStreetMap's servers, which receive your IP address and the areas requested.
- **Terrain check:** only when you tap Check terrain in Line of sight, the app sends the coordinates of up to 64 points along the line between the two ends you picked to Open-Meteo (api.open-meteo.com) to get ground heights. Open-Meteo receives those coordinates and your IP address. Nothing is sent until you tap.
- **Radio over Wi-Fi:** if you connect to a radio by address, the app talks directly to that address.
- **MQTT feeds:** only if you add a broker, the app connects to the broker you chose and it receives your IP address and connection details.
- **Sharing and export:** files and text leave the app only when you share or save them yourself. Exports aren't encrypted unless you choose a password-protected backup, and a team setup includes your channel keys.
- **Community moderation:** off unless you turn it on (menu → Community moderation). While it is on, the app downloads the moderators' advisory ban lists (node IDs and case numbers only) from sentinel-relay.meshmayhem.org every few hours. When you report a node, it sends that node's ID and name, the reason you pick, your optional note and, if you leave it ticked, the one message you reported (at most 280 characters). An appeal sends the case number, your statement and any contact you give. NOTORYX moderators read reports and appeals; your own name, node ID and location are not sent with a report, but the relay receives your IP address. Turning it off deletes the downloaded lists and any unsent reports.
- **Network stats sharing:** off unless you turn it on (menu → Privacy → Share network stats). While it is on, the app adds up what your connected radios hear and every 5 minutes sends sentinel.meshmayhem.org one small summary for each mesh (MeshCore and Meshtastic apart): how many packets were heard, the best signal, the most hops and a short scrambled ID for each node it could tell apart, so a node heard by several people is counted once. The totals are shown on meshmayhem.org. No message text, names, keys or locations are sent, your own radios are left out, and nothing in a summary identifies you, but the server receives your IP address. It keeps a scrambled form of that address for a day to limit how often one address can send, and the summaries for 30 days. The demo radios are never counted. Turning it off stops the counting and drops anything not yet sent.
- **Automatic sending:** only if you turn them on, auto-replies and a distress beacon send messages through your radio by themselves. A beacon includes your radio's position when known.

## Permissions
- **Bluetooth:** to find and connect to your radio.
- **Location:** Android versions before 12 require it for Bluetooth scanning. The compass screen (open a node on the map, then Compass) reads your phone's location only if you have already allowed it, or when you tap "Use phone location". It is used on the phone to work out the distance and direction to that node; it is not saved, not sent over the mesh and not sent anywhere else. The compass itself uses the phone's motion sensors, also only on the phone.
- **Camera:** to scan QR codes, only while the scanner is open.
- **Fingerprint, face or passcode:** only if you turn on App lock. The check happens in your phone's system, and the app never sees the result beyond pass or fail.
- **Notifications and foreground service:** to alert you to messages and keep the radio connected in the background when you turn that on.

QR codes are read on your phone by Google's ML Kit barcode component, which may send Google device and usage diagnostics. It does not send camera images.

## Children
The app is not directed at children under 13.

Questions or requests: bastionappsupport@gmail.com

Effective date: November 28, 2026
