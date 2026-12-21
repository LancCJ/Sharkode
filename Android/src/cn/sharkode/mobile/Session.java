package cn.sharkode.mobile;

import android.content.Context;
import android.security.keystore.*;
import android.util.Base64;
import org.json.JSONObject;
import javax.crypto.*;
import javax.crypto.spec.GCMParameterSpec;
import java.security.KeyStore;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;

final class Session {
    private static SecretKey key() throws Exception {
        KeyStore store=KeyStore.getInstance("AndroidKeyStore");store.load(null);
        if(store.containsAlias("sharkode.session"))return (SecretKey)store.getKey("sharkode.session",null);
        KeyGenerator gen=KeyGenerator.getInstance("AES","AndroidKeyStore");
        gen.init(new KeyGenParameterSpec.Builder("sharkode.session",KeyProperties.PURPOSE_ENCRYPT|KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes("GCM").setEncryptionPaddings("NoPadding").build());
        return gen.generateKey();
    }
    static void save(Context ctx,JSONObject state)throws Exception{
        save(ctx,primarySlot(ctx),state);
    }
    static void save(Context ctx,String slot,JSONObject state)throws Exception{
        Cipher c=Cipher.getInstance("AES/GCM/NoPadding");c.init(Cipher.ENCRYPT_MODE,key());
        String sealed=Base64.encodeToString(c.getIV(),2)+"."+Base64.encodeToString(c.doFinal(state.toString().getBytes(StandardCharsets.UTF_8)),2);
        ctx.getSharedPreferences("sharkode",0).edit().putString(slot,sealed).apply();
    }
    static JSONObject read(Context ctx)throws Exception{
        String slot=primarySlot(ctx);
        JSONObject current=read(ctx,slot);
        if(current!=null)return current;
        if(CloudEndpoint.DEFAULT.equals(CloudEndpoint.get(ctx))){
            JSONObject legacy=read(ctx,"session");
            if(legacy!=null){save(ctx,slot,legacy);ctx.getSharedPreferences("sharkode",0).edit().remove("session").apply();return legacy;}
        }
        return null;
    }
    static JSONObject read(Context ctx,String slot)throws Exception{
        String sealed=ctx.getSharedPreferences("sharkode",0).getString(slot,null);if(sealed==null)return null;
        String[] halves=sealed.split("\\.");Cipher c=Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.DECRYPT_MODE,key(),new GCMParameterSpec(128,Base64.decode(halves[0],2)));
        return new JSONObject(new String(c.doFinal(Base64.decode(halves[1],2)),StandardCharsets.UTF_8));
    }
    private static String primarySlot(Context ctx)throws Exception{
        byte[] digest=MessageDigest.getInstance("SHA-256").digest(CloudEndpoint.get(ctx).getBytes(StandardCharsets.UTF_8));
        StringBuilder key=new StringBuilder("session.");
        for(byte b:digest)key.append(String.format(java.util.Locale.ROOT,"%02x",b));
        return key.toString();
    }
}
