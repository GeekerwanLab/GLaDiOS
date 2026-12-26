#include <assert.h>
#include <string.h>
#include <strings.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
typedef uint16_t WCHAR;
typedef unsigned UINT;
typedef int NTSTATUS;
enum {STATUS_SUCCESS=0,STATUS_INVALID_PARAMETER=-1};
struct madeira_kmt_identity { UINT vendor,device; const char *driver_version, *name; };
static int path_reports;
static int capture_log(int fd,const char *format,...){
 if(strncmp(format,"[fx-path]",9))return 0;
 assert(fd==2 && !strcmp(format,"[fx-path] NGX service parameters supplied\n"));
 path_reports++;
 return 0;
}
#define dprintf capture_log
#include "fx_kmt.h"
#undef dprintf
static int count;
#define check(x) do { count++; assert(x); }while(0)
static void verify_route(const char *route){
 struct madeira_kmt_identity a={0x10de,0x2684,"32.0.15.8157","NVIDIA GeForce RTX 4090"};
 struct bcd_registry_query p={0};
 unsigned char b[1074];
 int status=42;
 int expected_reports=path_reports;
 const char *dir="C:\\Windows\\System32";
 const struct { UINT type,value_type;const char *key,*value; } cases[]={
  {1,1,"DriverVersion",a.driver_version},
  {1,1,"driverdesc",a.name},
  {1,1,"providername","NVIDIA"},
  {1,1,"HardwareInformation.AdapterString",a.name},
  {0,4,"{41FCC608-8496-4DEF-B43E-7D9BD675A6FF}",NULL},
  {2,0,"",dir},
  {0,1,"NGXCore\\NGXPath",dir},
  {0,1,"Parameters\\NGXCore\\NGXPath",dir},
  {0,1,"parameters\\NGXcore\\ngxPATH",dir}
 };
 for (unsigned k=0;k<sizeof(cases)/sizeof(cases[0]);k++){
  const char *val=cases[k].value;
  p=(struct bcd_registry_query){.type=cases[k].type,.value_type=cases[k].value_type};
  for (UINT j=0;cases[k].key[j];j++)p.key[j]=cases[k].key[j];
  for(unsigned n=0;n<=1072;n++){
   memset(b,0xa5,sizeof b);memcpy(b+1,&p,sizeof p);
   status=42;
   check(!bcd_registry_shape(b+1,n,&a,&status,NULL));
   check(!bcd_registry_shape(b+1,n,&a,&status,"native"));
   check(!bcd_registry_shape(b+1,n,&a,&status,"xess"));
   check(!bcd_registry_shape(b+1,n,&a,&status,"dualx"));
   check(!bcd_registry_shape(b+1,n,NULL,&status,route));
   a.vendor=0x1002;check(!bcd_registry_shape(b+1,n,&a,&status,route));a.vendor=0x10de;
   a.device=0x2544;check(!bcd_registry_shape(b+1,n,&a,&status,route));a.device=0x2684;
   check(status==42 && memcmp(b+1,&p,sizeof p)==0);
   check(path_reports==expected_reports);
   check(bcd_registry_shape(b+1,n,&a,&status,route));
   if(!strcasecmp(cases[k].key,"Parameters\\NGXCore\\NGXPath") && n>=544+(strlen(dir)+1)*2)
    expected_reports=1;
   check(path_reports==expected_reports);
   if(n<552){check(status==STATUS_INVALID_PARAMETER);continue;}
   check(status==0 && b[0]==0xa5 && b[n+1]==0xa5);
   struct bcd_registry_query t;memcpy(&t,b+1,sizeof t);
   UINT need=val?(strlen(val)+1)*2:4;
   check(t.returned==need && t.result==(n<544+need));
   if(t.result){check(b[545]==0xa5);continue;}
   if (!val) check(!memcmp(b+545,"\x01\0\0\0",4));
   else for(UINT i=0;i<need/2;i++){check(b[545+i*2]==val[i] && b[546+i*2]==0);}
  }
 }
 for(int i=0;i<6;i++){
   p=(struct bcd_registry_query){.type=1,.value_type=1};
   if(i==0)p.flags=1;if(i==1)p.index=2;if(i==2)p.type=5;if(i==3)p.value_type=99;if(i==4)memset(p.key,'B',520);
   memcpy(b,&p,sizeof p);check(!bcd_registry_shape(b,1072,&a,&status,route));check(!memcmp(&p,b,sizeof p));
 }
 const char *service="Parameters\\NGXCore\\NGXPath";
 const struct { UINT type,value_type,flags,index;const char *key; } denied[]={
  {1,1,0,0,service}, {0,4,0,0,service}, {0,1,1,0,service}, {0,1,0,1,service},
  {0,1,0,0,"Parameters\\NGXCore\\NGXPath2"},
  {0,1,0,0,"Other\\NGXCore\\NGXPath"},
  {0,1,0,0,"Parameters\\NGXCore\\FullPath"}
 };
 for(unsigned k=0;k<sizeof(denied)/sizeof(denied[0]);k++){
  p=(struct bcd_registry_query){.type=denied[k].type,.value_type=denied[k].value_type,
    .flags=denied[k].flags,.index=denied[k].index};
  for(UINT j=0;denied[k].key[j];j++)p.key[j]=denied[k].key[j];
  memset(b,0xa5,sizeof b);memcpy(b,&p,sizeof p);status=42;
  check(!bcd_registry_shape(b,1072,&a,&status,route));
  check(status==42 && !memcmp(&p,b,sizeof p) && b[sizeof p]==0xa5);
 }
 check(path_reports==1);
}
int main(void){
 verify_route("dual");
 verify_route("ngx");
 printf("virtual KMT adapter %d checks PASS\n",count);
}
