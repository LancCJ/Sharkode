package cn.sharkode.mobile;

import android.media.*;
import android.os.*;
import okhttp3.*;
import okio.ByteString;
import org.json.JSONObject;

final class LiveVoice {
    interface Listener{void update(String text,boolean done,boolean error);}
    private static final OkHttpClient HTTP=new OkHttpClient();
    private final Handler main=new Handler(Looper.getMainLooper());
    private final Main app;
    private final Listener listener;
    private volatile boolean released,cancelled;
    private WebSocket socket;
    volatile float level;
    LiveVoice(Main app,Listener listener){this.app=app;this.listener=listener;}
    void start(String token){
        Request r=new Request.Builder().url(app.host.endpoint().replaceFirst("^https://","wss://")+"/v1/speech/live").header("Authorization","Bearer "+token).build();
        socket=HTTP.newWebSocket(r,new WebSocketListener(){
            public void onOpen(WebSocket ws,Response response){new Thread(()->record(ws),"sharkode-mic").start();}
            public void onMessage(WebSocket ws,String message){try{
                JSONObject event=new JSONObject(message);String text=event.optString("text");boolean done=event.getBoolean("done");
                if(event.has("error")){fail(event.getString("error"));return;}
                main.post(()->{if(!cancelled){listener.update(text,done,false);if(done)cancel();}});
            }catch(Exception e){fail();}}
            public void onFailure(WebSocket ws,Throwable e,Response response){fail();}
        });
        main.postDelayed(()->{if(!cancelled&&!released)finish();},89000);
    }
    private void record(WebSocket ws){
        AudioRecord rec=null;
        try{
            if(!released&&!cancelled){
                int min=AudioRecord.getMinBufferSize(16000,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT);
                rec=new AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION,16000,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT,Math.max(6400,min));
                rec.startRecording();byte[] data=new byte[3200];
                while(!released&&!cancelled){int n=rec.read(data,0,data.length);double sum=0;for(int i=0;i+1<n;i+=2){int sample=(data[i+1]<<8)|(data[i]&255);sum+=(double)sample*sample;}if(n>1)level=Math.min(1f,(float)Math.sqrt(sum/(n/2))/6500f);if(n<=0||ws.queueSize()>128000||!ws.send(ByteString.of(data,0,n)))throw new IllegalStateException();}
            }
            if(!cancelled&&!ws.send("finish"))fail();
        }catch(Exception e){fail();}finally{if(rec!=null)rec.release();}
    }
    void finish(){released=true;main.postDelayed(()->{if(!cancelled)fail();},10000);}
    void cancel(){cancelled=true;main.removeCallbacksAndMessages(null);if(socket!=null)socket.cancel();}
    private void fail(){fail("实时转写未完成，请检查网络后重试");}
    private void fail(String reason){main.post(()->{if(!cancelled){cancel();listener.update(reason,true,true);}});}
}
