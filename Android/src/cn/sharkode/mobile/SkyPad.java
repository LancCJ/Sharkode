package cn.sharkode.mobile;

import android.graphics.*;
import android.graphics.drawable.Drawable;
import android.view.*;

final class SkyPad extends View {
    private final Main app;
    private final SkyTalk sky;
    private final boolean orb;
    private final Drawable stars;
    private final Paint fill=new Paint(1),rim=new Paint(1),ink=new Paint(1);
    private final RectF box=new RectF();
    SkyPad(Main app,SkyTalk sky,boolean orb){
        super(app);this.app=app;this.sky=sky;this.orb=orb;
        stars=app.getDrawable(app.drawableId("sky_sparkles")).mutate();stars.setTint(Color.WHITE);
        fill.setColor(Color.BLACK);
        rim.setStyle(Paint.Style.STROKE);
        ink.setColor(Color.WHITE);ink.setTypeface(Typeface.create("sans-serif-medium",0));
        ink.setStrokeCap(Paint.Cap.ROUND);ink.setStrokeWidth(app.dp(2));
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
        refresh();
    }
    void refresh(){
        String label=sky.status.isEmpty()?(sky.pilot?"按住 · Pilot":"按住 · Skydive"):sky.status;
        if(!label.equals(getContentDescription()))setContentDescription(label);
        invalidate();
    }
    @Override protected void onSizeChanged(int w,int h,int oldW,int oldH){
        rim.setShader(new LinearGradient(0,0,w,h,new int[]{0xff32ade6,Color.WHITE,0xff5856d6},null,Shader.TileMode.CLAMP));
    }
    @Override protected void onDraw(Canvas c){
        float mid=getHeight()/2f;
        int inset=app.dp(1);
        box.set(inset,inset,getWidth()-inset,getHeight()-inset);
        if(sky.active)fill.setShadowLayer(app.dp(10),0,0,0x7032ade6);else fill.clearShadowLayer();
        c.drawRoundRect(box,mid,mid,fill);rim.setStrokeWidth(app.dp(sky.active?2:1));c.drawRoundRect(box,mid,mid,rim);
        String label=orb?"":getContentDescription().toString();
        float room=Math.max(1,getWidth()-app.dp(58));
        ink.setTextSize(app.dp(17));
        float width=ink.measureText(label);
        if(width>room){ink.setTextSize(ink.getTextSize()*room/width);width=room;}
        float x=(getWidth()-width)/2f-(orb?0:app.dp(5));
        if(!orb)c.drawText(label,x+app.dp(20),mid-(ink.ascent()+ink.descent())*.5f,ink);
        c.save();c.translate(x-(orb?0:app.dp(5)),mid);
        float scale=1+sky.power*.38f;c.scale(scale,scale);
        if(sky.active){
            for(int i=-2;i<=2;i++){
                float a=app.dp(i*4),b=app.dp(i==0?9:Math.abs(i)==1?6:3);c.drawLine(a,-b,a,b,ink);
            }
        }else{int r=app.dp(10);stars.setBounds(-r,-r,r,r);stars.draw(c);}
        c.restore();
    }
    @Override public boolean onTouchEvent(MotionEvent event){
        switch(event.getActionMasked()){
            case MotionEvent.ACTION_DOWN:
                getParent().requestDisallowInterceptTouchEvent(true);sky.press(this);break;
            case MotionEvent.ACTION_CANCEL:case MotionEvent.ACTION_UP:case MotionEvent.ACTION_POINTER_DOWN:
                sky.release(this,event.getActionMasked()==MotionEvent.ACTION_UP);break;
        }
        return true;
    }
    @Override protected void onDetachedFromWindow(){sky.release(this,false);super.onDetachedFromWindow();}
}
