# xVeil Web · Your first conversation

[Open xVeil Web](https://veilnetwork.github.io/xVeil/app/)

Use a **test identity**. Do not enter a recovery certificate or link your
primary profile on the shared GitHub Pages origin. The preview currently
uses Russian controls. Their labels appear below.

## Sign in

1. Select **Создать личность** (Create identity). Enter a password of at
   least 12 characters twice and press **Создать и войти** (Create and sign in).
   Keep the tab open until creation finishes.
2. On subsequent visits, select **Войти** (Sign in). To use an existing test
   identity from the installed app, select **Привязать устройство** (Link device).
3. Keep the default network settings. The browser discovers a production node
   from signed announcements. Nostr relays see your IP address and the selected
   node receives your device ID.

## Send the first message

1. Both participants open **Чаты** (Chats) and select **Подготовить личность к переписке**
   (Prepare identity for messaging). Review what will be shared before confirming
   publication of the public keys.
2. Select **Скопировать приглашение** (Copy invitation) and exchange invitations.
   Paste the other person's invitation under **Новый чат** (New chat).
   Press **Проверить ключ собеседника** (Check contact key).
3. One person selects **Запросить переписку** (Request chat). The other selects
   **Принять запрос на переписку** (Accept chat request). Enter a message
   and press **Отправить** (Send). Confirm receipt on the other device.

## If you cannot start a chat

A network check tests connectivity only. Return to the identity screen and sign
in. To resume a conversation, check the contact ID again. The browser keeps
the last 100 messages locally. Clearing site data can remove the local profile.
The **Облако** (Cloud) tab requires linking and syncing with the installed app.

Use **Своя сеть** (Custom network) only for a private setup. Ask the node owner
for the WSS address and verify the full node ID through a separate trusted
channel. Public discovery requires no manual addresses.

## Link the browser to the app

1. In a separate browser profile without a saved key, choose **Привязать устройство**
   (Link device). Enter the test identity ID, paste its invitation or scan its identity QR code.
2. In the installed app, open **My devices → Link new device → Scan**.
   Scan the browser code and confirm the new device. Complete the exchange within 30 minutes.
3. In the browser select **Сканировать ответ** (Scan response) or paste the response.
   Set a password of at least 12 characters, confirm linking and follow the remaining
   prompts on both devices. Publish this device's key after signing in.

## Features and limits

| Task | How to proceed |
| --- | --- |
| Files and cloud | Keep both devices online. The browser can send files up to 16 MiB each. Use the installed app for larger files. |
| Chat archive | Export an encrypted archive without identity keys in the app. In the linked browser, open the chat and select **Из архива** (From archive). The archive limit is 32 MiB. |
| Collaboration | Open **Общие документы** (Shared documents) in an accepted chat. Create a note, task list or calendar. Set permissions and wait for delivery confirmation. |
| Communities | If an owner shared community details, look for **Сообщества собеседника** (Contact's communities) in your chat with the owner. |
| Media | Open **Медиа чата** (Chat media). For large attachments, select **Загрузить** (Download) in the conversation first. |

## Calls

Both participants open the chat. In the browser select **Позвонить** (Call) or
**Видео** (Video). In the Android, macOS or iOS app choose a call marked
**Browser**. The system WebView must support WebRTC and the contact must have P2P
permission. To receive a call in the app, allow direct calls for that identity.

Audio and video travel directly over WebRTC. Your contact may learn your network
address. This mode is unavailable with anonymous routing. NAT can prevent a direct
connection. Keep the chat open for the duration of the call.
