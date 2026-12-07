/* P0 dependency feasibility only; NOT the production DAV collection validator.
 * Proves bounded SAX parsing, DTD rejection and per-context resource denial.
 */
#include <libxml/parser.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef struct { xmlParserCtxt *parser; int depth; int rejected; int resources; } State;
static void reject(State *s) { s->rejected=1; xmlStopParser(s->parser); }
static void subset(void *ctx, const xmlChar *name, const xmlChar *external, const xmlChar *system) {
    (void)name; (void)external; (void)system; reject(ctx);
}
static void start(void *ctx,const xmlChar *name,const xmlChar *prefix,const xmlChar *uri,int namespaces,const xmlChar **ns,int attributes,int defaults,const xmlChar **attrs) {
    (void)name;(void)prefix;(void)uri;(void)namespaces;(void)ns;(void)defaults;(void)attrs;
    State *s=ctx; if(++s->depth>12 || attributes>64)reject(s);
}
static void end(void *ctx,const xmlChar *name,const xmlChar *prefix,const xmlChar *uri) {
    (void)name;(void)prefix;(void)uri; State *s=ctx; --s->depth;
}
static xmlParserErrors deny(void *ctx,const char *url,const char *id,xmlResourceType type,xmlParserInputFlags flags,xmlParserInput **out) {
    (void)url;(void)id;(void)type;(void)flags; State *s=ctx; ++s->resources; *out=NULL; return XML_IO_LOAD_ERROR;
}
int main(int argc,char **argv) {
    if(argc!=2)return 2;
    FILE *file=fopen(argv[1],"rb"); if(!file)return 2;
    char bytes[65537]; size_t size=fread(bytes,1,sizeof(bytes),file); fclose(file);
    if(size==0 || size>65536)return 1;
    State s={0}; xmlSAXHandler sax={0}; sax.initialized=XML_SAX2_MAGIC;
    sax.internalSubset=subset; sax.externalSubset=subset;
    sax.startElementNs=start; sax.endElementNs=end;
    s.parser=xmlCreatePushParserCtxt(&sax,&s,NULL,0,NULL); if(!s.parser)return 2;
    xmlCtxtSetResourceLoader(s.parser,deny,&s);
    if(xmlCtxtSetOptions(s.parser,XML_PARSE_NO_XXE|XML_PARSE_NONET|XML_PARSE_NOERROR|XML_PARSE_NOWARNING)!=0)return 2;
    int rc=xmlParseChunk(s.parser,bytes,(int)size,1);
    int accepted=rc==0 && !s.rejected && s.resources==0 && s.depth==0;
    xmlFreeParserCtxt(s.parser);
    return accepted?0:1;
}
