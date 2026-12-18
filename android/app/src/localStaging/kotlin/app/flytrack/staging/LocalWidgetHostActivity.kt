package app.flytrack.staging

import android.app.Activity
import android.appwidget.AppWidgetHost
import android.appwidget.AppWidgetManager
import android.os.Bundle
import android.widget.LinearLayout

/** Local-only real Android host for two instances of the unchanged production Glance widget. */
class LocalWidgetHostActivity : Activity() {
    private lateinit var host:AppWidgetHost
    override fun onCreate(state:Bundle?) {
        super.onCreate(state)
        check(packageName=="com.flightnudge.app.localstaging")
        host=AppWidgetHost(this,6255)
        if(intent.getBooleanExtra("cleanup",false)){host.deleteHost();finish();return}
        val ids=java.io.File(filesDir,"cleanup-widget-ids").readText().split(",").map {it.toInt()}
        val manager=AppWidgetManager.getInstance(this)
        val column=LinearLayout(this).apply {orientation=LinearLayout.VERTICAL;setPadding(40,180,40,40)}
        ids.forEachIndexed {index,id->
            val view=host.createView(this,id,requireNotNull(manager.getAppWidgetInfo(id)))
            val width=if(index==0) 200 else 160
            val height=if(index==0) 120 else 60
            column.addView(view,LinearLayout.LayoutParams((width*resources.displayMetrics.density).toInt(),(height*resources.displayMetrics.density).toInt()))
        }
        setContentView(column)
    }
    override fun onStart(){super.onStart();host.startListening()}
    override fun onStop(){host.stopListening();super.onStop()}
}
