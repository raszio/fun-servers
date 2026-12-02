// scripts/fastdl-rewrite.js -> CloudFront Function (cloudfront-js-2.0, viewer request) of an App's fastdl
// distribution. scripts/aws-fastdl-setup.sh replaces __DOWNLOAD_PATH__ with the path of the App's
// sv_downloadurl (e.g. /cstrike/). The HL client asks for <sv_downloadurl><file>, e.g. /cstrike/maps/de_x.bsp;
// the origin path is the App's bucket prefix (/cs16), so strip the download path: /cs16/maps/de_x.bsp.
// Anything outside the download path is a 404.
function handler(event) {
  var request = event.request;
  var path = '__DOWNLOAD_PATH__';
  if (request.uri.indexOf(path) !== 0) {
    return { statusCode: 404, statusDescription: 'Not Found' };
  }
  request.uri = request.uri.substring(path.length - 1);
  return request;
}
