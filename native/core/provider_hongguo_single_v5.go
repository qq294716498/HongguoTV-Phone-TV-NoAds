// SPDX-License-Identifier: GPL-3.0-only
package core

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/md5"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/bits"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

const hongguoSingleV5Path = "/novel/player/video_model/v1/"
const hongguoSingleV5URL = "https://api5-normal-sinfonlinea.fqnovel.com" + hongguoSingleV5Path

func hongguoSinglePlayerLadon(timestamp uint32, prefix []byte) string {
	hash := md5.Sum(append(append([]byte(nil), prefix...), "8662"...))
	digest := []byte(hex.EncodeToString(hash[:]))
	left, right := binary.LittleEndian.Uint64(digest), binary.LittleEndian.Uint64(digest[8:])
	queue := []uint64{binary.LittleEndian.Uint64(digest[16:]), binary.LittleEndian.Uint64(digest[24:])}
	var keys [34]uint64
	for i := range keys {
		keys[i] = left
		mixed := (bits.RotateLeft64(right, -8) + left) ^ uint64(i)
		queue = append(queue, mixed)
		left = mixed ^ bits.RotateLeft64(left, 3)
		right, queue = queue[0], queue[1:]
	}
	data := hongguoCommentPad([]byte(strconv.FormatUint(uint64(timestamp), 10) + "-1611921764-8662"))
	for offset := 0; offset < len(data); offset += 16 {
		left, right := binary.LittleEndian.Uint64(data[offset:]), binary.LittleEndian.Uint64(data[offset+8:])
		for _, key := range keys {
			right = key ^ (left + bits.RotateLeft64(right, -8))
			left = right ^ bits.RotateLeft64(left, 3)
		}
		binary.LittleEndian.PutUint64(data[offset:], left)
		binary.LittleEndian.PutUint64(data[offset+8:], right)
	}
	return base64.StdEncoding.EncodeToString(append(append([]byte(nil), prefix...), data...))
}

func hongguoSinglePlayerArgus(query string, body []byte, timestamp uint32, deviceID, iid, versionName string, nonce uint32) string {
	var message []byte
	varint := func(field, value uint64) {
		message = binary.AppendUvarint(message, field*8)
		message = binary.AppendUvarint(message, value)
	}
	bytesField := func(field uint64, value []byte) {
		message = binary.AppendUvarint(message, field*8+2)
		message = binary.AppendUvarint(message, uint64(len(value)))
		message = append(message, value...)
	}
	var bodyDigestInput []byte
	if len(body) == 0 {
		bodyDigestInput = make([]byte, 16)
	} else {
		sum := md5.Sum(body)
		bodyDigestInput = sum[:]
	}
	bodyHash := hongguoSM3(bodyDigestInput)
	var queryHash [32]byte
	if query == "" {
		queryHash = hongguoSM3(make([]byte, 16))
	} else {
		queryHash = hongguoSM3([]byte(query))
	}
	var counters []byte
	for _, item := range [][2]uint64{{1, 1}, {2, 1}, {3, 1}, {7, 0xc792eccc}} {
		counters = binary.AppendUvarint(counters, item[0]*8)
		counters = binary.AppendUvarint(counters, item[1])
	}
	var device []byte
	device = binary.AppendUvarint(device, 1*8+2)
	device = binary.AppendUvarint(device, 6)
	device = append(device, "NX551J"...)
	device = binary.AppendUvarint(device, 2*8)
	device = binary.AppendUvarint(device, 8196)
	device = binary.AppendUvarint(device, 4*8)
	device = binary.AppendUvarint(device, 0x80e0d800)

	varint(1, 1077940818)
	varint(2, 2)
	varint(3, uint64(nonce))
	bytesField(4, []byte("8662"))
	bytesField(5, []byte(deviceID))
	bytesField(6, []byte("1611921764"))
	bytesField(7, []byte(versionName))
	bytesField(8, []byte("v04.04.05-ov-android"))
	varint(9, 134744640)
	bytesField(10, make([]byte, 8))
	varint(11, 0)
	varint(12, uint64(timestamp<<1))
	bytesField(13, bodyHash[:6])
	bytesField(14, queryHash[:6])
	bytesField(15, counters)
	bytesField(16, []byte(iid))
	bytesField(20, []byte("none"))
	varint(21, 738)
	bytesField(23, device)
	varint(25, 2)

	raw, _ := hex.DecodeString("fc78e0a9657a0c748ce51559903ccf03510e51d3cff232d71343e88a321c5304")
	var rounds [72]uint64
	for i := 0; i < 4; i++ {
		rounds[i] = binary.LittleEndian.Uint64(raw[i*8:])
	}
	for i := 4; i < len(rounds); i++ {
		mixed := bits.RotateLeft64(rounds[i-1], -3) ^ rounds[i-3]
		mixed ^= bits.RotateLeft64(mixed, -1)
		rounds[i] = ^rounds[i-4] ^ mixed ^ (uint64(0x3dc94c3a046d678b)>>uint((i-4)%62))&1 ^ 3
	}
	data := hongguoCommentPad(message)
	for offset := 0; offset < len(data); offset += 16 {
		left, right := binary.LittleEndian.Uint64(data[offset:]), binary.LittleEndian.Uint64(data[offset+8:])
		for _, round := range rounds {
			left, right = right, left^(bits.RotateLeft64(right, 1)&bits.RotateLeft64(right, 8))^bits.RotateLeft64(right, 2)^round
		}
		binary.LittleEndian.PutUint64(data[offset:], left)
		binary.LittleEndian.PutUint64(data[offset+8:], right)
	}
	mask := []byte{0xf2, 0xf7, 0xfc, 0xff, 0xf2, 0xf7, 0xfc, 0xff}
	tail := []byte{0xea, 0xfb, 0x2c, 0xfe, 0x85, 0x68, 0x51, 0x91, 0x54}
	frame := make([]byte, 0, len(mask)+len(data)+len(tail)+2)
	frame = append(frame, mask...)
	frame = append(frame, data...)
	frame = append(frame, tail...)
	for i := len(mask); i < len(frame); i++ {
		frame[i] ^= mask[i%len(mask)]
	}
	for left, right := 0, len(frame)-1; left < right; left, right = left+1, right-1 {
		frame[left], frame[right] = frame[right], frame[left]
	}
	frame = append(frame, 0x61, 0x6f)
	container := hongguoCommentPad(frame)
	aesKey, _ := hex.DecodeString("d31e3718288a1027baab59f146a09a9c")
	aesIV, _ := hex.DecodeString("ea180a0336ed352fcd24e4d50018ae54")
	block, _ := aes.NewCipher(aesKey)
	cipher.NewCBCEncrypter(block, aesIV).CryptBlocks(container, container)
	return base64.StdEncoding.EncodeToString(append([]byte{0xf2, 0x81}, container...))
}

func signHongguoSingleV5Request(request *http.Request, body []byte, now time.Time, deviceID string) error {
	if err := signHongguoMobileCleanRequest(request, body, now); err != nil {
		return err
	}
	var nonce [11]byte
	if _, err := rand.Read(nonce[:]); err != nil {
		return err
	}
	rawQuery := request.URL.RawQuery
	parsedQuery := request.URL.Query()
	timestamp := uint32(now.Unix())
	ticket := parsedQuery.Get("_rticket")
	if ticket == "" {
		ticket = strconv.FormatInt(now.UnixMilli(), 10)
	}
	versionName := parsedQuery.Get("version_name")
	if versionName == "" {
		versionName = "7.4.3.32"
	}
	request.Header.Set("X-Ss-Req-Ticket", ticket)
	request.Header.Set("X-Xs-From-Web", "0")
	request.Header.Set("X-Gorgon", hgXGorgonWithFlags(rawQuery, body, timestamp, hgRandInt(65536), [2]byte{0, 0}, 0x040a0300))
	request.Header.Set("X-Argus", hongguoSinglePlayerArgus(rawQuery, body, timestamp, deviceID, parsedQuery.Get("iid"), versionName, hgRandUint32()))
	request.Header.Set("X-Ladon", hongguoSinglePlayerLadon(timestamp, nonce[2:6]))
	return nil
}

func hongguoSingleV5Query(identity hongguoDeviceIdentity) url.Values {
	query := url.Values{
		"aid": {"8662"}, "app_name": {"novelread"},
		"version_code": {"74332"}, "manifest_version_code": {"74332"}, "update_version_code": {"74332"},
		"version_name": {"7.4.3.32"},
		"channel":      {"vivo_8662_64"}, "device_platform": {"android"}, "os": {"android"},
		"ssmix": {"a"}, "device_type": {"PGT-AN10"}, "device_brand": {"HONOR"},
		"language": {"zh"}, "os_api": {"31"}, "os_version": {"12"},
		"resolution": {"1920*1080"}, "dpi": {"280"}, "ac": {"wifi"},
		"host_abi": {"arm64-v8a"}, "dragon_device_type": {"phone"},
		"pv_player": {"74332"}, "compliance_status": {"0"}, "need_personal_recommend": {"1"},
		"player_so_load": {"1"}, "is_android_pad_screen": {"0"},
		"rom_version": {"V417IR+release-keys"},
		"iid":         {identity.InstallID}, "cdid": {identity.CDID}, "device_id": {identity.DeviceID},
	}
	if identity.EGDI != "" {
		query.Set("klink_egdi", identity.EGDI)
	}
	return query
}

func parseHongguoSingleV5Model(content []byte) (map[string]any, error) {
	var result map[string]any
	decoder := json.NewDecoder(bytes.NewReader(content))
	decoder.UseNumber()
	if err := decoder.Decode(&result); err != nil || result == nil {
		return nil, errors.New("红果单集播放信息格式异常")
	}
	code := firstNonEmpty(mapString(result, "code", "Code", "status_code"), mapString(nestedMap(result, "BaseResp"), "StatusCode"))
	if code != "" && code != "0" {
		return nil, fmt.Errorf("红果单集播放接口返回错误（%s）", truncate(code, 20))
	}
	data := nestedMap(result, "data")
	if len(data) == 0 {
		return nil, errors.New("红果单集接口未返回播放数据")
	}
	raw, hasNested := data["video_model"]
	if !hasNested || raw == nil {
		switch data["video_list"].(type) {
		case []any, map[string]any:
			return data, nil
		default:
			return nil, errors.New("红果单集接口未返回播放模型")
		}
	}
	if text, ok := raw.(string); ok {
		trimmed := strings.TrimSpace(text)
		if trimmed != "" && !strings.HasPrefix(trimmed, "{") {
			if decoded, err := base64.StdEncoding.DecodeString(trimmed); err == nil {
				raw = string(decoded)
			}
		}
	}
	return hongguoVideoModel(raw)
}

func (d *Downloader) fetchHongguoSingleV5Model(ctx context.Context, videoID string) (providerMedia, error) {
	budget := hongguoVideoTabTimeout(ctx)
	requestCtx, cancel := context.WithTimeout(context.WithValue(ctx, hongguoMobileModelKey{}, true), budget)
	defer cancel()
	identity, err := d.ensureHongguoDeviceIdentity(requestCtx)
	if err != nil {
		return providerMedia{}, err
	}
	payload := []byte(`{"biz_param":{"detail_page_version":0,"device_level":1,"need_all_video_definition":true,"need_mp4_align":false,"use_os_player":false,"use_server_dns":false,"video_platform":3},"video_id":"` + videoID + `"}`)
	var compressed bytes.Buffer
	writer := gzip.NewWriter(&compressed)
	if _, err = writer.Write(payload); err != nil {
		return providerMedia{}, err
	}
	if err = writer.Close(); err != nil {
		return providerMedia{}, err
	}
	body := compressed.Bytes()
	query := hongguoSingleV5Query(identity)
	endpoint := hongguoSingleV5URL
	if pinned := hongguoPinnedHost(hongguoRouteFromContext(ctx)); pinned != "" {
		endpoint = "https://" + pinned + hongguoSingleV5Path
	}
	request, err := http.NewRequestWithContext(requestCtx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return providerMedia{}, err
	}
	request.Header.Set("User-Agent", hongguoMobileUserAgent)
	request.Header.Set("Accept", "application/json")
	request.Header.Set("Content-Type", "application/json; charset=utf-8")
	request.Header.Set("Content-Encoding", "gzip")
	request.Header.Set("X-Ss-Stub", strings.ToUpper(hgHex(hgMD5(body))))
	var signingErr error
	transport := *d.client
	transport.Jar = nil
	transport.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	response, err := d.doPreparedCatalogRequestWithClient(request, budget, func(prepared *http.Request) {
		now := time.Now()
		query.Set("_rticket", strconv.FormatInt(now.UnixMilli(), 10))
		prepared.URL.RawQuery = query.Encode()
		signingErr = signHongguoSingleV5Request(prepared, body, now, identity.DeviceID)
		if signingErr != nil {
			cancel()
		}
	}, &transport)
	if signingErr != nil {
		return providerMedia{}, signingErr
	}
	if err != nil {
		return providerMedia{}, err
	}
	content, readErr := io.ReadAll(io.LimitReader(response.Body, (2<<20)+1))
	response.Body.Close()
	if readErr != nil {
		return providerMedia{}, readErr
	}
	if err = requestCtx.Err(); err != nil {
		return providerMedia{}, err
	}
	if response.StatusCode != http.StatusOK || catalogResponseBlockReason(response, content) != "" {
		return providerMedia{}, d.catalogResponseError(request, response, content)
	}
	if response.Header.Get("Retry-After") != "" {
		return providerMedia{}, errors.New("红果单集播放接口要求稍后重试")
	}
	if len(content) > 2<<20 {
		return providerMedia{}, errors.New("红果单集播放信息超过大小限制")
	}
	if len(bytes.TrimSpace(content)) == 0 {
		return providerMedia{}, fmt.Errorf("%w（单集 v5，HTTP 200，正文 0 字节；设备身份已保留）", errHongguoEmptyResponse)
	}
	model, err := parseHongguoSingleV5Model(content)
	if err != nil {
		return providerMedia{}, err
	}
	if !hongguoModelHasVideoList(model) && hongguoFallbackAddress(model["fallback_api"]) == "" {
		return providerMedia{}, errors.New("红果单集接口未返回所选集的可播放媒体")
	}
	return d.resolveHongguoModelMedia(requestCtx, model)
}
