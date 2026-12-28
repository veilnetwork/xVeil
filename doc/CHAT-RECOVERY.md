# Keep chatting during a Veil outage

Available in native xVeil 0.14.13. These settings are unavailable in
0.14.12 and the browser preview. This guide covers messaging, files,
calls and note sync between linked devices.

## If a message is already queued

Open the chat menu → **Chat connections**. Check for a direct connection,
a Veil relay or Nostr. Keep the same profile and conversation. xVeil retries
automatically when a route returns. Typing the text again creates a second
message. Only the recipient can confirm delivery. A relay acknowledgment
means the relay accepted the data.

- If both devices already run Yggdrasil, check P2P permissions.
- If you set up Nostr earlier, check that you still share a relay.
- If you have a temporary relay invitation, verify it with the sender.
- If you have no shared network or reachable relays, leave the message
  queued. A Mainline DHT address alone cannot deliver it.

If you wrote to a group or channel while offline, reopen the same profile
and wait for a connection. In a two-desktop Yggdrasil test, both sides
received the queued messages after restart without duplicates. If the owner
removed you while you were offline, the app disables posting once it
receives the removal decision.

In group or channel settings, select **Check group connections**. A pending
sync means the local queue still holds updates or receipts. Recipients may
already have seen your post. Wait for connectivity and refresh the check
before resending it. In a channel, the notice covers the whole community.
An empty queue does not prove that anyone has read the message.

## Prepare a direct connection over Yggdrasil

1. On each device, open **Settings → Privacy → Direct connections and
   signatures** in a non-anonymous identity. Check the Yggdrasil mode.
   - **Built-in** is selected for new profiles. Leave **Use system Yggdrasil**
     off. On Linux, Windows, macOS and Android builds with the bundled
     worker, xVeil starts the node with the profile once you enable it
     and allow P2P. No separate app is needed. The neighbour sees your IP
     address. A connection to it does not guarantee your contact is online.
   - **System** is an explicit choice if the built-in node is unavailable
     or you already run Yggdrasil. Start the system node and select
     **Use system Yggdrasil**. Older profiles may already use this mode.
     Review the [IPv6 firewall rules](https://yggdrasil-network.github.io/faq.html)
     for the system interface and disable unnecessary LAN forwarding.
     xVeil P2P permissions apply only to the app.
2. Enable **Yggdrasil**, allow direct connections with the contact and
   restart xVeil. Check **P2P connection** in the chat menu.
3. While Veil is available, open the chat on both devices to exchange
   addresses. For first contact, select **Include my Yggdrasil address**
   when creating an invitation. Anyone with the link or QR code can see it.

Direct delivery requires both devices to be online at the same time.
A change of address or port may require a new invitation.
System Yggdrasil [derives the IPv6 address from its node's Ed25519 public key](https://github.com/yggdrasil-network/yggdrasil-go/blob/v0.5.15/src/address/address.go#L40-L87).
xVeil reads that address from the network interface. Switching xVeil
identities on the same node keeps the address. Contacts can link profiles
by that address.

After an abrupt restart of the built-in node, the direct connection can
take more than a minute to recover. In one test it took 80 seconds.
Keep the profile open and let xVeil retry queued messages. If you enabled
Nostr for this conversation, eligible updates can arrive there while you
wait. Calls and file data still need a working media or file route.

### Choose routing neighbours

Open **Routing neighbours** before enabling the built-in node. Restart
xVeil after saving. Only one routing neighbour is active at a time.

- **Automatic** tries the last working address for up to seven days,
  then asks Mainline DHT for voluntary announcements when BitTorrent
  discovery is allowed. Anyone can announce an address. The client
  verifies a signed Yggdrasil greeting, connects with that key pinned
  and remembers up to twelve recent address/key pairs. This is trust
  on first use. Supply your own pins for stronger assurance. Bundled
  independent neighbours remain the last resort.
- **Only my neighbours** skips public discovery and the cache. Enter up
  to eight public IPv4 TCP addresses, one per line, as `IPv4:port#key`.
  Use the 64 lowercase hexadecimal digits of the neighbour's public key.
- **My neighbours first** tries those entries before public discovery.

The neighbour and DHT respondents can see your IP when contacted.
Selecting only your neighbours affects this lookup. Other Veil discovery
settings remain independent. A key pin checks the responding node against
the selected source. It cannot guarantee the operator's availability.
An isolated node has no TUN interface or LAN forwarding.

### How xVeil checks an address

During automatic exchange the device signs the addresses and ports,
identity and device IDs, recipient, time and request for a reply. For a
hybrid identity xVeil checks the device signature against the delegation
in the identity document. You do not need your recovery phrase. The
Yggdrasil node keeps its own key.

An announcement is accepted for two minutes. A verified address may stay
in the encrypted profile for up to seven days for reconnection. Before
dialing a delegated device, xVeil checks its authorization again.
The signature identifies who announced the address. Connecting checks
reachability and the identity of the node at that address.

After upgrading, xVeil ignores unsigned Yggdrasil addresses from older
automatic exchanges. Update both devices and open the chat. If there is
no other connection, exchange fresh invitations over a trusted channel.

## Prepare Nostr fallback

1. While directly connected to the contact, open the chat menu →
   **Nostr fallback**. If the app reports missing or expired certificates,
   restore the direct connection to refresh them.
2. One participant selects **Create code** and sends the code to the other
   in a secure chat. It contains both participants’ IDs. Save the same code
   and at least one shared Nostr relay address on both devices. Enter up to
   four `wss://` addresses, one per line. Ask the relay operator for the URL.
3. If Veil relays are available but messages are stuck, both participants
   can enable **Use Nostr even when Veil relays are available**. xVeil pauses
   this route when you have a direct connection to the contact.
4. For groups and channels, enable **Groups and communities over Nostr**
   in this chat on both devices. Older settings allow personal chat only.
   Your choice covers all shared groups and communities with this contact,
   including invitations and membership updates. Set it separately for
   each contact.

A relay may answer reads while refusing new events. The chat distinguishes
an explicit rejection by all selected relays from a missing confirmation.
If preparation failed, xVeil did not send that publication to any relay.
For one minute after a failed publication, read responses alone do not
give this route priority for group delivery. A newer successful publication
clears the warning immediately. Only the recipient can confirm delivery.

In a group or channel, open **Chat synchronization → Check group connections**.
This local check counts each member once. It shows direct connections,
including Yggdrasil, the Veil relay status and recent Nostr relay responses
for other members. A relay response does not confirm delivery.
For members without a direct connection, the panel counts chats with group
updates disabled locally, contacts whose certificates need refreshing,
routes paused by relay settings and routes without recent replies separately.
For eligible chats, the panel also distinguishes a failure to prepare a
publication, rejection by all selected relays and missing confirmation.
These counts concern the latest publication to each contact in the past
minute. It may have been a private message. Check the relay settings in
the private chat after a rejection. A missing confirmation alone cannot
tell you whether a relay stored the message.
To refresh certificates, connect directly in Veil. If xVeil cannot read
the Nostr settings, it reports an unknown status.

The next member in the ring always takes the first neighbor slot. With a
limit of one, this is the only slot. For remaining slots, xVeil prefers
direct connections, then permitted routes with recent Nostr responses.
xVeil checks permission again before sending over Nostr.

With this option on, you can ask a group member for an attachment.
A member with a stored copy can reply with the file ID, name and size.
Nostr carries this exchange in encrypted form. The file itself needs a
separate connection. If you restart xVeil, request the file again.

If both contacts allow direct connections and address sharing over Nostr,
xVeil can continue the pending download over Yggdrasil. You do not need to
tap **Download** again while connecting. xVeil polls Nostr every 30 seconds.

Nostr relays see your IP, timing, message size and conversation label.
They can retain encrypted data or discard it before the recipient comes online.

## Connect to a temporary relay

Open **Settings → Privacy → Direct connections and signatures →
Temporary relay**. Paste an invitation from a trusted source.
If the contact sent an address through a configured Nostr chat, open
**Nostr fallback → Find this contact’s relay** in that chat.
Check the IP and ID, then select **Connect to this relay**.
The relay sees your IP. Searching alone does not open a connection.

To help others, plug in your device, turn off power saving and choose an
address participants can reach. Under **Temporary relay**, select
**Prepare in advance**. Creating a key can take over 15 minutes.
Start the relay during an outage and share the invitation. It supports
up to eight connections for up to 15 minutes. A home router may limit
access to devices on the same local network.

If some participants may regain access to a regular relay before others,
select **Link relays when service returns** before starting the temporary
relay. This setting applies to one session. Your temporary relay will try
to connect to one returning regular relay, which will see your IP and
relay ID. While the link is active, participants on different relays can
exchange personal, group and channel messages.

The temporary relay stops after it sees a stable regular connection for
30 seconds, even if some participants are still offline. Leave pending
messages in the queue. They can be delivered when a shared route returns.

Each run uses a new ID by default. To avoid generating a key each time,
stop the relay, turn on **Reusable relay identity** and confirm with
**Create and use**. xVeil saves the key in the encrypted profile on this
device. Other nodes can use a stable ID to link sessions and IP addresses.

While the relay is stopped, you can change your choice.

- Turn off **Reusable relay identity** to resume using one-time IDs.
  The key stays in the profile. Turning the setting back on restores
  the previous ID without mining again.
- Select **Replace relay identity** to change the stable ID. Cancelling
  preparation keeps the previous key. Once the replacement succeeds,
  start the relay and send a new invitation.

## If a group attachment stops downloading

Keep the download open. If another member has a complete copy and can
share it, xVeil can resume after the last verified piece. You do not
need to choose a source. If everyone with a copy is offline, wait for
one of them to reconnect. Using Yggdrasil requires a reachable direct
route between the participants.

## Check a channel

First try a personal chat with the participant. Invite them to the community,
wait for acceptance, post text in the channel and ask for a reply.
Enabling Nostr still requires the participant to accept the invitation.
Reaching one contact does not guarantee delivery to all members.

## Arrange a direct connection through Nostr

Both participants need to allow P2P for the contact and enable **Arrange
P2P over Nostr** in this chat's fallback settings. This separately permits
sharing addresses and ports inside sealed messages. Save the settings and
open the chat. Offers expire after two minutes. Check both device clocks
if they differ significantly.

Wait for a direct connection under **Chat connections**. Sending a file
over Yggdrasil requires a reachable node address. Nostr carries the offers.
It cannot guarantee NAT traversal and does not store the file bytes.
Disabling address exchange cannot recall addresses already received.

### One-to-one calls without Veil relays

Select **Audio call** or **Video call** in the chat. If both contacts
allow P2P and have enabled **Arrange P2P over Nostr**, xVeil can look
for a fresh address as soon as you call. You can start before the next
30-second mailbox poll. Nostr relays can observe the timing of the extra
request. The ringing signal, audio and video require a live connection.

Keep both devices online. If messages arrive but calls fail, open the chat
on both devices to refresh addresses and check Yggdrasil connectivity.
A reachable address is still required.

### Group calls without Veil relays

Before calling, add each other as contacts, allow P2P and check the direct
connection in each private chat. Start a call in the group. **Direct (P2P)**
appears on the participant's tile when a direct media channel is attached.
It indicates the route and cannot confirm that audio is audible.

Each pair needs a working route. To find a fresh address when starting or
joining a room, both contacts can enable **Groups and communities over Nostr**
and **Arrange P2P over Nostr** in their private chat. xVeil checks recent
encrypted addresses for that contact. The relay can see the timing of the
request. Ringing, audio and video still require a live connection.

Anonymous identities do not use P2P. After a permission
change or disconnection xVeil reassesses the route on the next check,
normally every five seconds. Without a direct link or Veil relays, a
participant may be inaudible even when text chat works.

On Windows, group calls and voice channels require the x64 build with
the native media engine. Native Windows ARM64 builds do not yet offer
these calls. If the group shows a crossed-out phone, select it for details.
Changing relays cannot add platform support. You can still call one
contact if the call buttons are available in a private chat.

If you can hear only one other person in a three-way call, check that
you and the missing participant both allow direct connections to each
other. The third participant does not forward audio between you. Once
the connection is back, stay in the call and wait for the next check.

## Check note sync

Open xVeil on two devices already linked to the same identity. Check
that they have a direct Yggdrasil connection. On the first device,
select **Personal cloud → New note**, enter some text and choose **Save**.
Open the note on the second device and compare the text. The title can
appear before the contents arrive.

If the second device is offline, save your edit on the first. Once the
devices can reach each other again, keep xVeil open on both. You do not
need to recreate the note. To download the text, a linked device with
a copy must be reachable. Removing a device can leave previously
downloaded copies on it.

If both linked devices are accepted contacts and have **Groups and
communities over Nostr** enabled for each other, they can exchange
encrypted note metadata while the direct connection is down. Keep both
profiles open for several 30-second polls. The version can appear before
the sender gets its receipt. To read the new text, reconnect to the
device holding it, for example over system Yggdrasil.

### Resume a file download

On the receiving device, open **Personal cloud → Keep on this device →
Selected**. In the file menu, enable **Auto-download to this device**.
After a disconnection, keep the device with the complete copy online.
When you reopen xVeil on the receiving device, it checks the saved pieces
and requests the missing ones once the connection returns.

In **Index only** mode, choose **Download to this device** to fetch a file
on demand. A name in the list does not guarantee that the whole file is
available offline.

### If you edited the same note on two devices while offline

Keep both devices online until they sync. Open the note in your personal
cloud and choose **Review versions**. If a version cannot be downloaded,
reconnect the device where you saved it and try again.

Compare the texts and copy the parts you want to keep into the merged
draft. Choose **Save merged version**, then **Save** in the note editor.
During version review the first step only prepares the draft. Once the
devices sync, both will show one version of the note.

## If you cannot find a community

In **Communities**, the magnifying glass searches your local list.
Select the identity that created the community and enter its name.
The globe with a magnifying glass opens **Find public communities**.
One valid signed announcement is enough for name or exact ID lookup.
You need a network connection. Desktop nodes can also reach the Veil DHT
over Yggdrasil without Veil relays.

To list an ordinary text channel, the owner selects **List channel in
search** when creating it or in its menu. Each device can list up to eight
names per community. After renaming a channel, opt in again. Channel
messages stay with members. Members and public subscribers can redistribute
the signed names while the owner's community descriptor is valid, up to
seven days. Individual availability records last up to two hours. Offline
nodes can miss a withdrawal and keep sharing an older list until it expires.

When creating a public community in the new form, you can enable
**List in public search**. The initial signed record fixes this choice.
Community settings show whether search is enabled. If it is off, an
administrator can select **Public join link → Create link**. The recipient
selects **Join with link**. Anyone with the link can join when an
administrator is online.

## If the community owner becomes unavailable

Beforehand, update all participating clients. In community settings open
**Community continuity**. The owner chooses a successor and two other
trusted members. Verify the three IDs before confirming. The owner can
revoke the appointment. If one of the three leaves, the owner must make
a new appointment.

When a handover is needed, each trusted member opens the same settings
and approves the transfer. After both approvals reach the successor,
the successor selects **Take ownership**. The community keeps its ID.
The previous owner becomes an administrator. A public transfer proof
includes the signers' IDs and signed log references. There is no waiting
period or automatic test of the owner's absence. The three people can
complete the handover even if the owner is online.

Without an appointment, a member can choose **Create continuation**.
This creates a private community with a new ID and a reference to the
original in settings. Invite people separately. The original, its members
and its history remain separate. Existing retention rules still apply.
Content lost from every device cannot be recovered through succession.

## If Mainline DHT bootstrap servers are unreachable

Mainline helps find nodes. With discovery enabled, xVeil reuses addresses
of responding nodes after a restart. For a first start without reachable
bootstrap servers, ask an operator or someone with a working Mainline client
for public IP addresses and UDP ports of DHT nodes.

In the overlay settings of a non-anonymous identity, enable **BitTorrent's
public index**, open **Mainline DHT addresses** and save up to three
addresses as `IPv4:port` or `[IPv6]:port`, one per line.
Restart xVeil. Leave the field empty for automatic discovery.
Nodes see your IP. If UDP is blocked, choose another route.
