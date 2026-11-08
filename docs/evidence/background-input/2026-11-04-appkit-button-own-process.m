#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <ptrauth.h>
#include <stdint.h>
#include <stdio.h>
// 只读当前自建进程加载的AppKit方法，不连接微信、不发送事件、不改变按键状态。
int main(void) { @autoreleasepool {
 Method method=class_getClassMethod(NSEvent.class,@selector(pressedMouseButtons));
 void *address=ptrauth_strip((void *)method_getImplementation(method),ptrauth_key_function_pointer);
 Dl_info info={0};dladdr(address,&info);
 printf("image=%s\naddress=%p\nbuttons=%lu\n",info.dli_fname,address,(unsigned long)NSEvent.pressedMouseButtons);
 void *publicFn=dlsym(RTLD_DEFAULT,"CGEventSourceButtonState");
 printf("CGEventSourceButtonState=%p\n",publicFn);
 uint32_t pw=((uint32_t *)publicFn)[6]; int64_t po=(int32_t)((pw&0x03ffffff)<<6)>>4; void *pt=(char *)publicFn+24+po; Dl_info pi={0};dladdr(pt,&pi);printf("public_helper=%p symbol=%s\n",pt,pi.dli_sname?:"?");
 uint32_t sw=((uint32_t *)pt)[28]; int64_t so=(int32_t)((sw&0x03ffffff)<<6)>>4; void *st=(char *)pt+112+so; Dl_info si={0};dladdr(st,&si);printf("source_zero_helper=%p symbol=%s\n",st,si.dli_sname?:"?");
 for(int j=0;j<80;j++)printf("publichelper %p %08x\n",((uint32_t *)pt)+j,((uint32_t *)pt)[j]);
 for(int j=0;j<24;j++)printf("public %p %08x\n",((uint32_t *)publicFn)+j,((uint32_t *)publicFn)[j]);
 uint32_t *code=address;
 for(int i=0;i<64;i++) {
  uint32_t word=code[i]; printf("%p %08x",code+i,word);
  if((word&0x7c000000)==0x14000000) {
   int64_t imm=(int32_t)((word&0x03ffffff)<<6)>>4;
   void *target=(char *)(code+i)+imm; Dl_info callee={0};dladdr(target,&callee);
   printf(" target=%p symbol=%s image=%s",target,callee.dli_sname?:"?",callee.dli_fname?:"?");
  }
  printf("\n");
  if(i==10) { uint32_t word2=code[i]; int64_t imm2=(int32_t)((word2&0x03ffffff)<<6)>>4; uint32_t *stub=(void *)((char *)(code+i)+imm2); for(int j=0;j<4;j++)printf("stub %p %08x\n",stub+j,stub[j]);
   if ((stub[0]&0x9f00001f)==0x90000011 && (stub[1]&0xffc003ff)==0x91000231 && stub[2]==0xf9400230) {
    uint32_t encoded=((stub[0]>>5)&0x7ffff)<<2 | ((stub[0]>>29)&3);
    int64_t pages=(int32_t)(encoded<<11)>>11;
    uintptr_t slot=((uintptr_t)stub&~(uintptr_t)4095)+(pages*4096)+((stub[1]>>10)&4095);
    void *resolved=ptrauth_strip(*(void **)slot,ptrauth_key_function_pointer);
    uint32_t rw=((uint32_t *)resolved)[6]; int64_t ro=(int32_t)((rw&0x03ffffff)<<6)>>4; void *rt=(char *)resolved+24+ro; Dl_info ri={0};dladdr(rt,&ri);printf("resolved_helper=%p symbol=%s\n",rt,ri.dli_sname?:"?");
    for(int j=0;j<32;j++)printf("resolvedhelper %p %08x\n",((uint32_t *)rt)+j,((uint32_t *)rt)[j]);
    for(int j=0;j<40;j++)printf("resolved %p %08x\n",((uint32_t *)resolved)+j,((uint32_t *)resolved)[j]);
    Dl_info resolvedInfo={0};dladdr(resolved,&resolvedInfo); printf("resolved_symbol=%s resolved_image=%s\n",resolvedInfo.dli_sname?:"?",resolvedInfo.dli_fname?:"?");
    printf("stub_slot=%p resolved=%p matches_CGEventSourceButtonState=%d\n",(void *)slot,resolved,resolved==dlsym(RTLD_DEFAULT,"CGEventSourceButtonState"));
   } }
 }
} }
