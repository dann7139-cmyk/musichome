import React from 'react';
import { Alert, Image, Pressable, Text, TextInput, View } from 'react-native';
import * as Picker from 'expo-image-picker';
import * as Manipulator from 'expo-image-manipulator';
import { makeTeamPanel } from '../../shared/TeamPanel';
import { supabase } from '../config/supabase';
import { COLORS, FONTS } from '../config/theme';

const tones = { normal: COLORS.text, title: COLORS.text, good: COLORS.green, late: '#FF9292', muted: '#ADB8B4' };
export default makeTeamPanel({
  rpc: (fn, args) => supabase.rpc(fn, args),
  confirm: message => new Promise(resolve => Alert.alert('Confirmar',message,[
    { text: 'Cancelar', style: 'cancel', onPress: () => resolve(false) },
    { text: 'Confirmar', onPress: () => resolve(true) },
  ],{cancelable:false})),
  pickPhoto: async () => {
    const result = await Picker.launchImageLibraryAsync({mediaTypes:['images'],allowsEditing:true,aspect:[1,1]});
    if (result.canceled) return null;
    const photo = await Manipulator.manipulateAsync(result.assets[0].uri,[{resize:{width:192}}],
      {format:Manipulator.SaveFormat.JPEG,compress:0.75,base64:true});
    if (!photo.base64) throw new Error('No se pudo leer la foto.');
    return 'data:image/jpeg;base64,'+photo.base64;
  },
  Box: ({children,row,card}) => <View style={[{gap:9},row && {flexDirection:'row',alignItems:'center',flexWrap:'wrap'},
    card && {borderColor:'#2A3430',borderWidth:1,padding:12,borderRadius:16,backgroundColor:COLORS.card}]}>{children}</View>,
  Line: ({children,tone='normal'}) => <Text selectable style={{flexShrink:1,fontFamily:tone==='normal'||tone==='muted'?FONTS.body:FONTS.bodySemiBold,
    fontSize:tone==='title'?16:14,color:tones[tone],lineHeight:21}}>{children}</Text>,
  Button: ({label,run,active,disabled}) => <Pressable accessibilityRole="button" disabled={disabled} onPress={run}
    style={{maxWidth:'100%',borderRadius:12,padding:11,minHeight:44,justifyContent:'center',backgroundColor:active?COLORS.greenMuted:COLORS.card2,opacity:disabled?0.5:1}}>
    <Text style={{color:active?COLORS.green:COLORS.text,fontFamily:FONTS.bodySemiBold,fontSize:13,textAlign:'center'}}>{label}</Text>
  </Pressable>,
  Field: ({label,value,change,numeric}) => <View style={{gap:5}}>
    <Text style={{fontFamily:FONTS.bodyMedium,fontSize:13,color:'#BBC4C0'}}>{label}</Text>
    <TextInput accessibilityLabel={label} autoCorrect={false} autoCapitalize="none" value={value}
      onChangeText={change} keyboardType={numeric?'decimal-pad':'default'}
      style={{padding:12,borderRadius:10,minHeight:44,color:COLORS.text,backgroundColor:COLORS.card2}}/>
  </View>,
  Photo: ({uri}) => <Image source={{uri}} style={{width:50,height:50,borderRadius:25}} />,
});
