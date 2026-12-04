# Chrome

## Open a URL and read a page

Commands supported by the launcher bridge:
`phone open "https://example.com" && sleep 2 && phone screen`

`phone open` hands the URL to Android's browser. Read the screen after the page has had a
moment to load. If Chrome is not the default handler, `phone launch chrome` first, then use
the same `phone open` command. Prefer visible text and `phone screen tap-text` over coordinates.

## Fill a web form

Read the page, then ask for every missing field together in one brief question. Do not invent values. Once the user replies, fill the related fields and submit (only with approval) in one chained command, then read the page once to verify. Typing may open a keyboard and resize the page, so close it before tapping the next field:
`phone screen tap-text "Name" && phone screen type "value" && phone screen key back && phone screen tap-text "Email" && phone screen type "value" && phone screen key back && phone screen`

Use the exact visible label from the screen. If a label is not pressable, inspect the current
screen and use its bounds for this action only. Do not submit without clear approval.
If that chained command reaches the submitted confirmation, stop; do not reopen or refill the form.
