package com.zouriel.terminal_launcher

import android.content.Context
import android.content.ContextWrapper
import org.junit.Assert.assertSame
import org.junit.Test

class ArchUserlandConfigTest {
    @Test fun returnsTheSameConfigurationInstance() {
        val context = object : ContextWrapper(null) {
            override fun getApplicationContext(): Context = this
            override fun getPackageName() = "com.zouriel.terminal_launcher"
        }

        assertSame(ArchUserland.config(context), ArchUserland.config(context))
    }
}
