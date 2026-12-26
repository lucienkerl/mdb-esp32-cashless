package xyz.vmflow

import android.app.Application
import xyz.vmflow.data.AccountGuard
import xyz.vmflow.data.WhatsAppSender
import xyz.vmflow.push.NotificationCenter
import xyz.vmflow.push.PushRepository

class VMflowApp : Application() {
    override fun onCreate() {
        super.onCreate()
        instance = this
        NotificationCenter.createChannels()
        PushRepository.init(this)
        AccountGuard.start()
        WhatsAppSender.start(this)
    }

    companion object {
        lateinit var instance: VMflowApp
            private set
    }
}
