package app.flytrack.staging

import android.os.Bundle
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import app.flytrack.data.remote.FlyTrackJson
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File

/** Shell-launched account screen in the isolated local APK. Reads only the private two-user fixture. */
class LocalExchangeActivity : ComponentActivity() {
    private data class Account(val id: String, val opaque: String)
    private lateinit var status: TextView
    private lateinit var controls: List<Button>
    private var accounts: List<Account> = emptyList()
    private var selected: Int? = null
    private val profile by lazy {
        EntryPointAccessors.fromApplication(applicationContext, LocalAuthEntryPoint::class.java).exchangeProfile()
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        controls = listOf("Show account A", "Show account B", "Reload profile").mapIndexed { i, title ->
            Button(this).also { button ->
                column.addView(button)
                button.text = title
                button.isEnabled = false
                button.setOnClickListener { show(if (i < 2) i else selected ?: return@setOnClickListener) }
            }
        }
        status = TextView(this)
        column.addView(status)
        setContentView(column)
        lifecycleScope.launch {
            try {
                accounts = withContext(Dispatchers.IO) {
                    val text = File(filesDir, "sdk-exchange.json").readText()
                    FlyTrackJson.parseToJsonElement(text).jsonObject.getValue("accounts").jsonArray.map {
                        Account(it.jsonObject.getValue("userId").jsonPrimitive.content, it.jsonObject.getValue("opaque").jsonPrimitive.content)
                    }
                }
                check(accounts.size == 2 && accounts[0].id != accounts[1].id)
                controls.take(2).forEach { it.isEnabled = true }
                status.text = "Select an account"
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                status.text = "Local account fixture unavailable"
            }
        }
    }

    private fun show(index: Int) {
        status.text = "Loading profile"
        controls.forEach { it.isEnabled = false }
        lifecycleScope.launch {
            try {
                val account = accounts[index]
                status.text = profile.load(account.id, account.opaque, accounts[1 - index].id)
                selected = index
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                status.text = "Profile unavailable"
            } finally {
                controls.forEach { it.isEnabled = true }
            }
        }
    }

}
