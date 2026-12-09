// ZB10S: проверка NPU - загрузить .rknn, прогнать N раз, напечатать время.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "rknn_api.h"
static double now(){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}
int main(int c,char**v){
  FILE*f=fopen(v[1],"rb"); if(!f){perror("model");return 1;}
  fseek(f,0,SEEK_END); long n=ftell(f); rewind(f); void*m=malloc(n); fread(m,1,n,f); fclose(f);
  rknn_context ctx; int r=rknn_init(&ctx,m,n,0,NULL); if(r){printf("init %d\n",r);return 1;}
  rknn_sdk_version ver; rknn_query(ctx,RKNN_QUERY_SDK_VERSION,&ver,sizeof ver); printf("api %s drv %s\n",ver.api_version,ver.drv_version);
  rknn_input_output_num io; rknn_query(ctx,RKNN_QUERY_IN_OUT_NUM,&io,sizeof io);
  rknn_tensor_attr a; memset(&a,0,sizeof a); a.index=0; rknn_query(ctx,RKNN_QUERY_INPUT_ATTR,&a,sizeof a);
  printf("in %s dims %d %d %d %d fmt %d out %d\n",a.name,a.dims[0],a.dims[1],a.dims[2],a.dims[3],a.fmt,io.n_output);
  int sz=a.dims[1]*a.dims[2]*a.dims[3]; unsigned char*buf=calloc(1,sz);
  rknn_input in; memset(&in,0,sizeof in); in.index=0; in.type=RKNN_TENSOR_UINT8; in.fmt=RKNN_TENSOR_NHWC; in.size=sz; in.buf=buf;
  int N=c>2?atoi(v[2]):20; double t0=0;
  for(int i=0;i<N;i++){ if(i==2)t0=now();
    rknn_inputs_set(ctx,1,&in); r=rknn_run(ctx,NULL); if(r){printf("run %d\n",r);return 1;}
    rknn_output o[8]; memset(o,0,sizeof o); for(int k=0;k<(int)io.n_output&&k<8;k++)o[k].want_float=0;
    rknn_outputs_get(ctx,io.n_output,o,NULL); rknn_outputs_release(ctx,io.n_output,o);}
  printf("avg %.2f ms/inference\n",(now()-t0)*1000/(N-2));
  rknn_destroy(ctx); return 0;}
