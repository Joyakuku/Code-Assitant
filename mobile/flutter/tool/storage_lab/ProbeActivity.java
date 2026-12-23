package io.github.try2love.code_assistant;

import android.app.Activity;
import android.os.Bundle;
import android.widget.TextView;

/** Optional visible host for systems that suspend a windowless test process. */
public final class ProbeActivity extends Activity {
    private TextView text;
    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        text = new TextView(this);
        int pad = Math.round(20 * getResources().getDisplayMetrics().density);
        text.setPadding(pad, pad, pad, pad);
        setContentView(text);
        progress("准备中");
    }
    void progress(String message) {
        runOnUiThread(() -> text.setText("CA Storage Lab\n仅测试合成数据，结束后自动关闭\n" + message));
    }
}
