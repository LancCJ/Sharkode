package cn.sharkode.mobile;

import android.os.SystemClock;
import android.view.*;
import android.widget.*;
import java.io.IOException;
import java.util.concurrent.*;
import static cn.sharkode.mobile.SkyWire.*;

/** The UI owns mode/press lifetimes; a serial worker is the sole mic-channel reader. */
final class SkyTalk {
    private final Main app;
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private volatile int ticket,released=-1;
    boolean pilot;
    private boolean ready,arming;
    String title(){return enabled?(pilot?"退出 Pilot":"退出实时传音"):"语音控制";}
    private peer.Link modeLink;
    private byte[] modeID;
    private View held;
    private SkyPad dock,orb;
    boolean enabled,mac,active;
    String status="";
    float power;
    SkyTalk(Main app){this.app=app;}
    boolean available(){return mac&&Main.isDisplay(app.target)&&app.watching();}
    private boolean valid(){return enabled&&available()&&!app.paused&&!app.frame.isEmpty()&&app.inputEnabled;}
    void observe(String platform){
        if(!platform.isEmpty()&&mac!="macos".equals(platform)){
            mac="macos".equals(platform);
            app.stage.requestLayout();
        }
        if(enabled&&!available()){reset();app.dock();}
        else if(held!=null&&!valid())stop();
    }
    private boolean checking;
    void toggle(View star){
        if(enabled){
            app.wave.clear();exit();app.dock();app.stage.glyphs();app.fullscreen.updateControls();return;
        }
        if(!available()||app.voiceDock.recording()||app.stage.editing())return;
        int epoch=app.generation;
        if(checking||app.host==null)return;
        HostClient client=app.host;
        checking=true;
        app.network.execute(()->{
            try{
                org.json.JSONObject policy=client.post("commerce/status",Main.obj());
                boolean found=false;
                if(!ProBenefits.restricted(policy,"SkydiveProOnly"))try{
                    org.json.JSONArray list=client.handle("remote",Main.obj("windows",Main.obj())).getJSONArray("windows");
                    for(int i=0;i<list.length();i++){
                        org.json.JSONObject item=list.getJSONObject(i);
                        if(!Main.isDisplay(item.optString("id"))&&"ChatGPT".equalsIgnoreCase(item.optString("app").trim())){found=true;break;}
                    }
                }catch(Exception ignored){}
                boolean chatGPT=found;
                app.main.post(()->{
                    checking=false;
                    if(epoch!=app.generation||client!=app.host||!star.isShown()||app.paused||!available()||enabled||app.voiceDock.recording()||app.stage.editing())return;
                    if(ProBenefits.restricted(policy,"SkydiveProOnly")){ProBenefits.show(app,policy);return;}
                    confirm(star,epoch,chatGPT);
                });
            }catch(Exception e){app.main.post(()->{
                checking=false;
                if(epoch==app.generation&&!app.paused)app.temporaryNote("无法检查 Skydive 权限，请稍后重试");
            });}
        });
    }
    private void confirm(View star,int epoch,boolean chatGPT){
        StationSheet.voiceModes(app,chatGPT?()->consent(star,epoch,false):null,()->consent(star,epoch,true));
    }
    private void consent(View star,int epoch,boolean usePilot){
        if(app.host==null||epoch!=app.generation||app.paused||!available())return;
        String key=app.host.deviceId()+"."+usePilot;
        android.content.SharedPreferences prefs=app.getSharedPreferences("voice-consent-v1",0);
        if(prefs.getBoolean(key,false)){enter(star,epoch,usePilot);return;}
        StationSheet.confirm(app,usePilot?"使用 Sharkode Pilot":"使用 Skydive",
            usePilot?"语音由阿里云听写，指令和窗口画面会发给 Mac 配置的模型。松手后自动操作电脑。":"将切换 Mac 音频输入，其他用麦应用也能听到。",
            "同意并继续",false,()->{prefs.edit().putBoolean(key,true).apply();enter(star,epoch,usePilot);},null);
    }
    private void enter(View star,int epoch,boolean usePilot){
        star.postDelayed(()->{
                if(epoch!=app.generation||!star.isShown()||app.paused||!available())return;
                app.wave.star(star,()->{
                    if(epoch!=app.generation||app.paused||!available()||app.voiceDock.recording())return;
                    pilot=usePilot;enabled=true;app.keyboard=false;app.dock();app.stage.glyphs();app.fullscreen.updateControls();prepare();
                });
            },300);
    }
    void mount(LinearLayout parent){
        dock=new SkyPad(app,this,false);
        LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(-1,app.dp(app.getResources().getConfiguration().orientation==2?50:64));
        lp.setMargins(app.dp(8),app.dp(7),app.dp(8),app.dp(8));parent.addView(dock,lp);
    }
    View floating(){orb=new SkyPad(app,this,true);return orb;}
    private void update(String text,boolean live,float level){
        status=text;power=level;
        if(active!=live){active=live;app.stage.recording(live);}
        if(dock!=null)dock.refresh();
        if(orb!=null){
            boolean changed=!text.equals(orb.getContentDescription());
            orb.refresh();
            if(changed&&orb.isShown()&&!live&&!text.isEmpty())app.temporaryNote(text);
        }
    }
    void pause(){
        if(!pilot){stop();return;}
        exit();app.dock();app.stage.glyphs();app.fullscreen.updateControls();
    }
    void stop(){
        if(!enabled||pilot&&held==null)return;
        finish(false);
    }
    private void finish(boolean submit){
        if(submit&&active)released=ticket;
        int t=++ticket;
        held=null;
        update(submit&&active&&pilot?"Pilot 正在处理":"",false,0);
        if(pilot&&ready)watch(t,modeLink,modeID,app.host);
    }
    void release(View pad,boolean up){if(held==pad)finish(up);}
    void reset(){
        if(pilot)sendExit(CLOSE);
        ++ticket;
        arming=ready=pilot=enabled=mac=false;held=null;
        update("",false,0);
        dock=orb=null;modeID=null;modeLink=null;
    }
    void close(){reset();worker.shutdown();}
    private void exit(){
        if(!pilot)sendExit(EXIT);
        reset();mac=true;
    }
    private void sendExit(int code){
        byte[] id=modeID;peer.Link link=modeLink;
        if(link!=null&&id!=null)worker.execute(()->{
            for(int n=0;n<3&&link.micReady();n++){
                try{link.sendMic(packet(code,id));}catch(Exception ignored){}
                SystemClock.sleep(80);
            }
        });
    }
    private void watch(int t,peer.Link link,byte[] id,HostClient host){
        worker.execute(()->{
            long next=0,last=SystemClock.elapsedRealtime();
            try{
                while(t==ticket&&link==app.direct.microphone(host)&&link.micReady()){
                    long now=SystemClock.elapsedRealtime();
                    if(now-last>5000)break;
                    if(now>=next){link.sendMic(packet(PING,id));next=now+650;}
                    byte[] data=link.readMic(80);
                    if(data==null||data.length<17)continue;
                    int code=reply(java.util.Arrays.copyOf(data,17),id);
                    if(code==0)continue;
                    last=now;
                    if(code==ENDED||code==4)break;
                    String msg;
                    switch(code){
                        case 32:msg="按住 · Pilot";break;
                        case 33:msg="Pilot 正在处理";break;
                        case 34:msg="已完成 · 按住继续";break;
                        case 35:case 36:msg=new String(data,17,data.length-17,java.nio.charset.StandardCharsets.UTF_8);break;
                        default:continue;
                    }
                    post(t,msg,false,0);
                }
            }catch(Exception ignored){}
            app.main.post(()->{if(ticket==t){pause();app.temporaryNote("Pilot 已退出");}});
        });
    }
    private void guide(int t,int code,String label){
        app.main.post(()->{
            if(t!=ticket||app.paused||app.isDestroyed())return;
            arming=false;stop();update("请检查 Mac 配置",false,0);
            String message=pilot?(code==0?"没有收到 Pilot 回应，请检查 Mac 版本和直连。":SkyWire.guide(code))+"\n\n在 Mac 打开「设置 → 连接与隐私 → Sharkode Pilot」，确认模型、开关和手机传音权限。":SkyWire.guide(code)+"\n\n在 Mac 打开 Sharkode → 设置 → Skydive 实时传音，按提示完成配置。\n本机识别码 · "+label;
            StationSheet.confirm(app,pilot?"配置 Sharkode Pilot":"配置 Skydive",message,
                "重新检测",false,()->{if(enabled)prepare();},null);
        });
    }
    private void post(int t,String message,boolean live,float level){
        app.main.post(()->{if(ticket==t)update(message,live,level);});
    }
    private void prepare(){
        if(pilot&&modeID!=null){sendExit(CLOSE);modeID=null;modeLink=null;}
        arming=pilot;ready=false;stop();update(pilot?"正在唤醒 Pilot":"正在检查 Skydive",false,0);
        start(false);
    }
    void press(View pad){
        if(held!=null||!valid()){if(enabled&&!valid())app.temporaryNote("请先连接 Mac 并允许控制输入");return;}
        if(pilot&&!ready){if(!arming)prepare();return;}
        if(!app.microphone()){update("允许麦克风后请重新按住",false,0);return;}
        app.speaker.stop();stop();held=pad;app.haptic(pad,HapticFeedbackConstants.VIRTUAL_KEY);
        update("正在连接麦克风",false,0);
        start(true);
    }
    private void start(boolean talk){
        int t=++ticket;
        boolean usePilot=pilot;
        byte[] mode=modeID;
        peer.Link original=modeLink;
        HostClient host=app.host;
        String device=host.deviceId();
        worker.execute(()->{
            try{
                peer.Link found=null;
                for(int n=0;n<30&&ticket==t;n++){
                    found=app.direct.microphone(host);
                    if(found!=null&&found.micReady())break;
                    SystemClock.sleep(60);
                }
                if(ticket!=t)return;
                if(found==null||!found.micReady())throw new IOException("请确认已直连并更新 Mac 端");
                peer.Link link=found;
                byte[] key=identity(app,device),id=random(16);
                String label=label(key);
                if(t!=ticket)return;
                if(link!=app.direct.microphone(host))throw new IOException("传音直连已切换，请重试");
                link.sendMic(packet(IDENTIFY,key));
                if(!talk||!usePilot)app.main.post(()->{if(t==ticket){modeLink=link;modeID=id;}});
                if(talk&&usePilot&&(mode==null||link!=original))throw new IOException("直连已切换，请重新开启 Pilot");
                if(!talk){
                    link.sendMic(packet(usePilot?ARM:PREPARE,id));
                    long until=SystemClock.elapsedRealtime()+4000,repeatAt=SystemClock.elapsedRealtime()+900;
                    while(t==ticket&&link==app.direct.microphone(host)&&SystemClock.elapsedRealtime()<until){
                        if(usePilot&&SystemClock.elapsedRealtime()>=repeatAt){
                            link.sendMic(packet(ARM,id));repeatAt=SystemClock.elapsedRealtime()+900;
                        }
                        int code=reply(link.readMic(45),id);
                        if(usePilot&&code==ARMED){
                            app.main.post(()->{
                                if(ticket!=t)return;
                                arming=false;ready=true;update("按住 · Pilot",false,0);
                                watch(t,link,id,host);
                            });
                            return;
                        }
                        if(usePilot&&code>=25&&code<=27){guide(t,code,label);return;}
                        if(!usePilot&&code==READY){post(t,"按住 · Skydive",false,0);return;}
                        if(code>=4&&code<=7){guide(t,code,label);return;}
                    }
                    if(usePilot){guide(t,0,label);return;}
                    post(t,"未确认 Skydive 状态，按住再试",false,0);
                    return;
                }
                try(Source mic=new Microphone()){
                    stream(link,id,new Listener(){
                        public boolean commit(){return released==t&&ticket==t+1&&link==app.direct.microphone(host);}
                        public boolean current(){return ticket==t&&link==app.direct.microphone(host);}
                        public void status(String text,boolean live,float level){post(t,text,live,level);}
                        public void denied(int code){guide(t,code,label);}
                    },mic,usePilot?mode:null);
                }
                if(usePilot)app.main.post(()->{if(ticket==t)pause();});
                else post(t,"传音已停止",false,0);
            }catch(Exception e){
                String text=e instanceof IOException?e.getMessage():"无法连接传音，请检查麦克风权限与 Mac 配置";
                app.main.post(()->{if(ticket==t){arming=false;stop();update(text,false,0);}});
            }
        });
    }
}
