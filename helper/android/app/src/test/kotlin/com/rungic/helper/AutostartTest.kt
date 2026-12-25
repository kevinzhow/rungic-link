// SPDX-License-Identifier: MIT
package com.rungic.helper

import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AutostartTest {
    @Test
    fun colorOsMiuiAndEmuiGetAPointer() {
        assertTrue(Autostart.pointer("OnePlus", "OnePlus")!!.contains("ColorOS"))
        assertTrue(Autostart.pointer("Xiaomi", "Redmi")!!.contains("自启动"))
        assertTrue(Autostart.pointer("HUAWEI", "HUAWEI")!!.contains("Rungic 助手"))
    }

    @Test
    fun stockAndOthersGetNone() {
        assertNull(Autostart.pointer("Google", "google"))
        assertNull(Autostart.pointer("motorola", "motorola"))
    }
}
