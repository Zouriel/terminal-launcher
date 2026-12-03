package com.zouriel.terminal_launcher

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import com.zouriel.asl.phone.PhoneEvents

/** New text messages, for `phone events sms` (needs `permissions sms`). */
class PhoneSmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        // A long message arrives as several parts in one broadcast.
        Telephony.Sms.Intents.getMessagesFromIntent(intent).orEmpty().groupBy { it.originatingAddress.orEmpty() }
            .forEach { (from, parts) ->
                PhoneEvents.hub.emit(
                    "sms",
                    mapOf("from" to from, "text" to parts.joinToString("") { it.messageBody.orEmpty() }, "time" to parts.first().timestampMillis),
                )
            }
    }
}
