package cn.sharkode.mobile;

import android.app.Dialog;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.os.Build;
import android.view.*;
import android.widget.*;

/** Shared grouped surface for sheets presented above the remote workspace. */
final class StationSheet extends Dialog {
    final Main app;
    final LinearLayout body;
    final TextView done;
    private final TextView heading;
    private final ScrollView scroll;
    private final LinearLayout shell;
    private final SheetMaterial material;
    private android.animation.ValueAnimator settling;
    private final boolean compact;
    private boolean outside=true;
    java.util.function.Consumer<Boolean> fitKeyboard;
    @Override public void setCancelable(boolean allowed){super.setCancelable(allowed);outside=allowed;}
    private int panelWidth(){
        android.util.DisplayMetrics metrics=app.getResources().getDisplayMetrics();
        int width=app.root.getWidth()>0?app.root.getWidth():metrics.widthPixels;
        return StageSizing.sheetWidth(width,metrics.density,compact);
    }
    private void motion(boolean centered){
        int style=app.getResources().getIdentifier(centered?"StationCenterMotion":"StationMotion","style",app.getPackageName());
        getWindow().setWindowAnimations(android.animation.ValueAnimator.areAnimatorsEnabled()?style:0);
    }
    private float heightLimit=.82f;
    private boolean collapsed;
    private android.animation.ValueAnimator expansion;
    void startHalfHeight(){collapsed=true;heightLimit=.41f;}
    private void expand(){
        if(!collapsed)return;
        collapsed=false;
        expansion=android.animation.ValueAnimator.ofFloat(heightLimit,.82f);
        expansion.setDuration(300);
        expansion.setInterpolator(new android.view.animation.DecelerateInterpolator(2));
        expansion.addUpdateListener(a->{heightLimit=(float)a.getAnimatedValue();scroll.requestLayout();});
        expansion.start();
    }
    @Override protected void onStop(){
        if(expansion!=null){expansion.cancel();expansion=null;}
        super.onStop();
    }


    StationSheet(Main app,String title) {this(app,title,false);}
    StationSheet(Main app,String title,boolean compact) {
        super(app);
        this.app=app;this.compact=compact;
        requestWindowFeature(Window.FEATURE_NO_TITLE);
        shell=app.column();
        android.graphics.drawable.ColorDrawable glass=new android.graphics.drawable.ColorDrawable(Color.TRANSPARENT);
        Window win=getWindow();
        win.setBackgroundDrawable(glass);
        win.setNavigationBarColor(Color.TRANSPARENT);
        win.setNavigationBarDividerColor(Color.TRANSPARENT);
        if(Build.VERSION.SDK_INT>=29)win.setNavigationBarContrastEnforced(false);
        win.setDimAmount(compact?.16f:.28f);
        win.setGravity(Gravity.BOTTOM);
        win.setSoftInputMode(Build.VERSION.SDK_INT>=30?WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING:WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        int width=panelWidth();
        boolean floating=compact||width>0;
        material=new SheetMaterial(app,shell,floating);shell.setBackground(material);
        shell.setPadding(app.dp(18),app.dp(7),app.dp(18),app.dp(12));
        View grip=new View(app);grip.setBackground(app.rounded(0x49696970,3));
        LinearLayout.LayoutParams gp=new LinearLayout.LayoutParams(app.dp(36),app.dp(5));gp.gravity=Gravity.CENTER_HORIZONTAL;
        shell.addView(grip,gp);
        FrameLayout header=new FrameLayout(app);shell.addView(header,-1,app.dp(54));
        TextView label=app.text(title,17);heading=label;label.setTypeface(Typeface.create("sans-serif-medium",0));
        label.setSingleLine(true);label.setEllipsize(android.text.TextUtils.TruncateAt.END);
        FrameLayout.LayoutParams centered=new FrameLayout.LayoutParams(-1,-1);centered.setMargins(app.dp(65),0,app.dp(65),0);header.addView(label,centered);
        done=app.text("完成",15);done.setBackground(chip(app,0xecffffff,20));
        header.addView(done,new FrameLayout.LayoutParams(app.dp(59),app.dp(36),Gravity.END|Gravity.CENTER_VERTICAL));
        if(compact)header.setVisibility(View.GONE);
        done.setOnClickListener(v->dismiss());
        if(title.equals("添加附件")||title.equals("设置"))done.setVisibility(View.GONE);
        View.OnTouchListener drag=new View.OnTouchListener(){
            float start;
            public boolean onTouch(View v,MotionEvent e){
                if(e.getActionMasked()==MotionEvent.ACTION_DOWN){if(settling!=null)settling.cancel();start=e.getRawY()-shell.getTranslationY();return true;}
                if(e.getActionMasked()==MotionEvent.ACTION_MOVE && start-e.getRawY()>app.dp(12))expand();
                float delta=Math.max(0,e.getRawY()-start);
                if(e.getActionMasked()==MotionEvent.ACTION_MOVE)move(delta);
                if(e.getActionMasked()==MotionEvent.ACTION_UP||e.getActionMasked()==MotionEvent.ACTION_CANCEL){
                    settle(delta>app.dp(70)&&e.getActionMasked()==MotionEvent.ACTION_UP);
                }
                return true;
            }
        };
        if(!compact||"邮箱登录".equals(title)){header.setOnTouchListener(drag);shell.setOnTouchListener(drag);}
        scroll=new ScrollView(app){
            float downX,downY;
            boolean dragging,eligible,expanding;
            final int slop=ViewConfiguration.get(app).getScaledTouchSlop();
            @Override public boolean dispatchTouchEvent(MotionEvent event){
                int action=event.getActionMasked();
                if(action==MotionEvent.ACTION_DOWN){
                    dragging=false;expanding=false;
                    eligible=(!compact||"邮箱登录".equals(title))&&!canScrollVertically(-1);
                    downX=event.getRawX();downY=event.getRawY();
                }
                float dy=event.getRawY()-downY;
                if(expanding)return true;
                if(collapsed && action==MotionEvent.ACTION_MOVE && dy < -slop
                        && -dy>Math.abs(event.getRawX()-downX) && !dragging && event.getPointerCount()==1){
                    MotionEvent cancel=MotionEvent.obtain(event);
                    cancel.setAction(MotionEvent.ACTION_CANCEL);
                    super.dispatchTouchEvent(cancel);cancel.recycle();
                    expanding=true;expand();return true;
                }
                if(!dragging&&eligible&&action==MotionEvent.ACTION_MOVE){
                    if(dy < -slop||Math.abs(event.getRawX()-downX)>slop||event.getPointerCount()!=1)eligible=false;
                    if(eligible&&dy>slop){
                        MotionEvent cancel=MotionEvent.obtain(event);
                        cancel.setAction(MotionEvent.ACTION_CANCEL);
                        super.dispatchTouchEvent(cancel);cancel.recycle();
                        if(settling!=null)settling.cancel();
                        dragging=true;
                    }
                }
                if(!dragging)return super.dispatchTouchEvent(event);
                if(action==MotionEvent.ACTION_MOVE)move(Math.max(0,dy-slop));
                if(action==MotionEvent.ACTION_UP||action==MotionEvent.ACTION_CANCEL){
                    dragging=false;settle(action==MotionEvent.ACTION_UP&&dy>app.dp(70));
                }
                return true;
            }
            @Override protected void onMeasure(int w,int h){
                int cap=(int)((app.root.getHeight()>0?app.root.getHeight():app.getResources().getDisplayMetrics().heightPixels)*heightLimit);
                super.onMeasure(w,MeasureSpec.makeMeasureSpec(Math.min(MeasureSpec.getSize(h),cap),MeasureSpec.AT_MOST));
            }
        };
        scroll.setVerticalScrollBarEnabled(false);
        body=app.column();body.setPadding(0,app.dp(6),0,app.dp(12));scroll.addView(body);shell.addView(scroll);
        shell.setFocusableInTouchMode(true);
        FrameLayout bounds=new FrameLayout(app);
        int gap=floating?app.dp(8):0;
        boolean centerPanel=compact&&width>0;
        motion(centerPanel);
        shell.setClickable(true);
        bounds.setOnClickListener(v->{if(outside)cancel();});
        bounds.addView(shell,new FrameLayout.LayoutParams(width,-2,centerPanel?Gravity.CENTER:Gravity.BOTTOM|Gravity.CENTER_HORIZONTAL));
        bounds.setPadding(gap,gap,gap,gap);
        setContentView(bounds);
        win.setLayout(-1,-1);
        win.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS);
        win.setStatusBarColor(Color.TRANSPARENT);
        win.getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR|View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);
        if(Build.VERSION.SDK_INT>=30){
            win.setDecorFitsSystemWindows(false);
            WindowManager.LayoutParams params=win.getAttributes();
            params.setFitInsetsTypes(0);
            win.setAttributes(params);
            win.getDecorView().setOnApplyWindowInsetsListener((view,insets)->{
                android.graphics.Insets safe=insets.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout());
                int keyboard=insets.getInsets(WindowInsets.Type.ime()).bottom;
                int bottom=floating?Math.max(safe.bottom,keyboard):keyboard;
                bounds.setPadding(gap+safe.left,gap+safe.top,gap+safe.right,gap+bottom);
                boolean tight=fitKeyboard!=null&&keyboard>0&&app.root.getHeight()-keyboard-safe.top<app.dp(380);
                if(fitKeyboard!=null)grip.setVisibility(tight?View.GONE:View.VISIBLE);
                shell.setPadding(app.dp(18),app.dp(tight?3:7),app.dp(18),app.dp(tight?4:12)+(floating||keyboard>0?0:safe.bottom));
                if(fitKeyboard!=null)fitKeyboard.accept(tight);
                return insets;
            });
        }
    }

    private void move(float dy){
        shell.setTranslationY(dy);
        material.invalidateSelf();
        getWindow().setDimAmount((compact?.16f:.28f)*Math.max(0,1-dy/Math.max(1,shell.getHeight())));
    }
    private void settle(boolean close){
        if(close&&!outside)close=false;
        settling=android.animation.ValueAnimator.ofFloat(shell.getTranslationY(),close?((View)shell.getParent()).getHeight()-shell.getTop()+app.dp(12):0);
        settling.setDuration(close?200:320);
        settling.setInterpolator(close?new android.view.animation.AccelerateInterpolator(1.1f):
            new android.view.animation.PathInterpolator(.18f,.86f,.22f,1f));
        settling.addUpdateListener(a->move((float)a.getAnimatedValue()));
        if(close)settling.addListener(new android.animation.AnimatorListenerAdapter(){
            boolean cancelled;
            public void onAnimationCancel(android.animation.Animator a){cancelled=true;}
            public void onAnimationEnd(android.animation.Animator a){
                if(!cancelled&&isShowing()){getWindow().setWindowAnimations(0);dismiss();}
            }
        });
        settling.start();
    }
    @Override public void onAttachedToWindow(){
        super.onAttachedToWindow();
        getWindow().getDecorView().requestApplyInsets();
        shell.post(material::sample);
    }
    @Override public void onDetachedFromWindow(){
        if(settling!=null)settling.cancel();
        material.clear();
        super.onDetachedFromWindow();
    }
    private static StationSheet compact(Main app,String title,String message){
        StationSheet dialog=new StationSheet(app,title,true);
        dialog.shell.getChildAt(0).setVisibility(View.GONE);dialog.motion(true);
        int width=Math.min(app.dp(340),app.getResources().getDisplayMetrics().widthPixels-app.dp(20));
        dialog.shell.setLayoutParams(new FrameLayout.LayoutParams(width,-2,Gravity.CENTER));
        if(!title.isEmpty()){TextView label=app.text(title,17);label.setTypeface(null,Typeface.BOLD);label.setPadding(0,app.dp(10),0,app.dp(10));dialog.body.addView(label);}
        if(message!=null){TextView detail=app.text(message,15);detail.setPadding(app.dp(6),0,app.dp(6),app.dp(14));dialog.body.addView(detail);}
        return dialog;
    }
    static void voiceModes(Main app,Runnable sky,Runnable pilot){
        StationSheet dialog=compact(app,"",null);
        for(boolean first:new boolean[]{true,false}){
            if(!first&&sky==null)continue;
            TextView button=app.text(first?"Sharkode Pilot":"Skydive",17);
            button.setTypeface(null,Typeface.BOLD);
            button.setGravity(Gravity.START|Gravity.CENTER_VERTICAL);
            button.setPadding(app.dp(18),0,app.dp(18),0);
            int mark=app.getResources().getIdentifier(first?"pilot_mark":"skydive_mark","drawable",app.getPackageName());
            button.setCompoundDrawablesRelativeWithIntrinsicBounds(mark,0,0,0);
            button.setCompoundDrawablePadding(app.dp(14));
            button.setBackground(chip(app,first?0xffebe4fe:0xffe0efff,20));
            LinearLayout.LayoutParams size=new LinearLayout.LayoutParams(-1,app.dp(66));
            size.bottomMargin=app.dp(9);
            dialog.body.addView(button,size);
            button.setOnClickListener(v->{dialog.dismiss();(first?pilot:sky).run();});
        }
        TextView cancel=app.text("取消",16);
        cancel.setGravity(Gravity.CENTER);cancel.setTextColor(0xff64646b);
        dialog.body.addView(cancel,-1,app.dp(48));cancel.setOnClickListener(v->dialog.cancel());
        dialog.show();
    }
    static void confirm(Main app,String title,String message,String accept,boolean destructive,Runnable action,Runnable cancel){
        StationSheet dialog=compact(app,title,message);
        LinearLayout buttons=app.row(dialog.body);buttons.setGravity(Gravity.CENTER);
        TextView back=app.text("取消",16);back.setBackground(chip(app,0xaeffffff,22));buttons.addView(back,new LinearLayout.LayoutParams(0,app.dp(44),1));back.setOnClickListener(v->dialog.cancel());
        buttons.addView(new View(app),app.dp(8),1);
        TextView yes=app.text(accept,16);yes.setTextColor(destructive?0xffb53530:-1);yes.setBackground(chip(app,destructive?0xaeffffff:0xff171718,22));
        buttons.addView(yes,new LinearLayout.LayoutParams(0,app.dp(44),1));yes.setOnClickListener(v->{dialog.dismiss();action.run();});
        if(cancel!=null)dialog.setOnCancelListener(d->cancel.run());
        dialog.show();
    }
    void hideHeader(){((View)heading.getParent()).setVisibility(View.GONE);}
    void search(String hint,java.util.function.Consumer<String> filter){
        hideHeader();
        EditText input=new EditText(app);
        input.setHint(hint);input.setTextSize(16);input.setTextColor(0xff191919);
        input.setHintTextColor(0xff737376);input.setSingleLine(true);
        input.setImeOptions(android.view.inputmethod.EditorInfo.IME_ACTION_SEARCH);
        input.setOnEditorActionListener((v,id,e)->{
            if(id!=android.view.inputmethod.EditorInfo.IME_ACTION_SEARCH)return false;
            app.getSystemService(android.view.inputmethod.InputMethodManager.class).hideSoftInputFromWindow(input.getWindowToken(),0);return true;
        });
        input.setPadding(app.dp(13),0,app.dp(13),0);
        input.setBackground(app.rounded(0x13767680,17));app.rowIcon(input,"magnify",0xff747476);
        LinearLayout.LayoutParams size=new LinearLayout.LayoutParams(-1,app.dp(42));
        size.setMargins(0,app.dp(16),0,app.dp(9));shell.addView(input,2,size);
        input.setOnFocusChangeListener((v,on)->{if(on)expand();});
        input.addTextChangedListener(new android.text.TextWatcher(){
            public void beforeTextChanged(CharSequence s,int start,int count,int after){}
            public void onTextChanged(CharSequence s,int start,int before,int count){}
            public void afterTextChanged(android.text.Editable s){
                filter.accept(s.toString().trim().toLowerCase(java.util.Locale.ROOT));scroll.scrollTo(0,0);
            }
        });
        shell.requestFocus();
        getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN|(Build.VERSION.SDK_INT>=30?WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING:WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE));
    }
    void navigationPage(String title){
        if(!title.equals("设置")){
        TextView large=app.text(title,32);large.setGravity(Gravity.START);large.setTypeface(Typeface.create("sans-serif",Typeface.BOLD));
        large.setPadding(app.dp(5),0,0,app.dp(12));body.addView(large,0);
        }else ((View)heading.getParent()).getLayoutParams().height=app.dp(30);
        heading.setAlpha(0);
        scroll.setOnScrollChangeListener((View v,int x,int y,int ox,int oy)->heading.setAlpha(Math.max(0,Math.min(1,(y-app.dp(12))/(float)app.dp(24)))));
    }
    void commit(String title,Runnable action){
        done.setText(title);done.setOnClickListener(v->{dismiss();action.run();});
    }
    static RippleDrawable chip(Main app,int color,int radius){
        return new RippleDrawable(ColorStateList.valueOf(0x19181718),app.rounded(color,radius),null);
    }
    LinearLayout group(){
        LinearLayout g=app.column();g.setBackground(app.rounded(0xdfffffff,18));g.setClipToOutline(true);
        LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(-1,-2);lp.bottomMargin=app.dp(13);
        body.addView(g,lp);return g;
    }
    void divide(LinearLayout g){
        View line=new View(app);line.setBackgroundColor(0x25585860);
        LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(-1,1);lp.leftMargin=app.dp(16);g.addView(line,lp);
    }
    TextView action(LinearLayout group,String title,int color,Runnable callback){
        if(group.getChildCount()>0)divide(group);
        TextView row=app.text(title,16);row.setTextColor(color);row.setGravity(Gravity.START|Gravity.CENTER_VERTICAL);
        row.setPadding(app.dp(16),app.dp(10),app.dp(16),app.dp(10));row.setMinHeight(app.dp(48));row.setBackground(chip(app,Color.TRANSPARENT,0));
        group.addView(row,-1,-2);row.setOnClickListener(v->callback.run());return row;
    }
    Switch toggle(LinearLayout group,String title,boolean checked){
        if(group.getChildCount()>0)divide(group);
        Switch s=new Switch(app);s.setText(title);s.setTextSize(16);s.setTextColor(0xff171719);s.setMinHeight(app.dp(49));
        s.setPadding(app.dp(16),0,app.dp(14),0);s.setSwitchMinWidth(app.dp(50));s.setSplitTrack(false);
        GradientDrawable track=app.rounded(-1,16);track.setSize(app.dp(48),app.dp(30));
        GradientDrawable thumb=app.rounded(-1,15);thumb.setSize(app.dp(26),app.dp(26));thumb.setStroke(1,0x22000000);
        s.setTrackDrawable(track);s.setThumbDrawable(new android.graphics.drawable.InsetDrawable(thumb,app.dp(2)));
        s.setTrackTintList(null);s.setThumbTintList(null);track.setTintList(new ColorStateList(new int[][]{{android.R.attr.state_checked},{}},new int[]{0xff34c759,0xffd7d7db}));
        s.setChecked(checked);group.addView(s,-1,-2);return s;
    }
}
