# Snapchat (com.snapchat.android)

## Send a chat message to someone
Shipped with Terminal Launcher. Coordinates differ between phones: once you have found this
phone's, write them into this lesson.
1. `phone launch snapchat && sleep 2 && phone screen`: it opens on the Chat list.
   If it doesn't, tap (Chat) in the bottom bar (#ngs_chat_icon_container).
2. Open the person's chat: `phone screen tap-text "<name as the list shows it>"`. Not in the
   list: tap Search (#hova_header_search_icon), `phone screen type "<name>"`, tap the result.
3. Type: tap the message box (the [tap,edit] node), then `phone screen type "<message>"`.
4. Send with the keyboard's Send/Enter key, at the bottom right of the keyboard. The keyboard
   isn't in `phone screen`, so its place is a coordinate; note it here once it works.
   Do NOT tap the icon at the right end of the text box: it is "DRAG TO CHANGE FONT SIZE",
   not send.
5. Check once with `phone screen`: the message shows in the chat.
Chain steps with `&&` and short `sleep`s in one command; every separate command is a slow round trip.
