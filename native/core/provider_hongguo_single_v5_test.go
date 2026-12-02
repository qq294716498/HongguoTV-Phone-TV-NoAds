package core

import (
	"context"
	"encoding/base64"
	"net/http"
	"testing"
)

func TestHongguoSinglePlayerArgusAndLadonFormat(t *testing.T) {
	argus1 := hongguoSinglePlayerArgus("aid=8662&device_id=3814621419673578", []byte("{}"), 1700000000, "3814621419673578", "3814621419677674", "7.3.9.32", 0x11223344)
	argus2 := hongguoSinglePlayerArgus("aid=8662&device_id=3814621419673578", []byte("{}"), 1700000000, "3814621419673578", "3814621419677674", "7.3.9.32", 0x11223344)
	if argus1 != argus2 {
		t.Fatal("argus output not deterministic")
	}
	rawArgus, err := base64.StdEncoding.DecodeString(argus1)
	if err != nil {
		t.Fatalf("argus base64 decode failed: %v", err)
	}
	if len(rawArgus) <= 34 || rawArgus[0] != 0xf2 || rawArgus[1] != 0x81 || (len(rawArgus)-2)%16 != 0 {
		t.Fatalf("unexpected argus envelope len=%d prefix=%x", len(rawArgus), rawArgus[:2])
	}
	prefix := []byte{0x78, 0x56, 0x34, 0x12}
	ladon1 := hongguoSinglePlayerLadon(1700000000, prefix)
	ladon2 := hongguoSinglePlayerLadon(1700000000, prefix)
	if ladon1 != ladon2 {
		t.Fatal("ladon output not deterministic")
	}
	rawLadon, err := base64.StdEncoding.DecodeString(ladon1)
	if err != nil {
		t.Fatalf("ladon base64 decode failed: %v", err)
	}
	if len(rawLadon) != 36 || string(rawLadon[:4]) != string(prefix) {
		t.Fatalf("unexpected ladon envelope len=%d", len(rawLadon))
	}
}

func TestHongguoSingleV5PrimarySupportsNestedAndDirectModels(t *testing.T) {
	directArray := `{"code":0,"data":{"video_list":[{"definition":"720p","vwidth":720,"vheight":1280,"bitrate":900000,"codec_type":"h264","main_url":"aHR0cHM6Ly9tZWRpYS5leGFtcGxlLnRlc3Qvc2luZ2xlLm1wNA=="}]}}`
	directMap := `{"code":0,"data":{"video_list":{"video_1":{"definition":"720p","vwidth":720,"vheight":1280,"bitrate":900000,"codec_type":"h264","main_url":"aHR0cHM6Ly9tZWRpYS5leGFtcGxlLnRlc3Qvc2luZ2xlLm1wNA=="}}}}`
	nestedModel := `{"video_list":{"video_1":{"definition":"720p","vwidth":720,"vheight":1280,"bitrate":900000,"codec_type":"h264","main_url":"aHR0cHM6Ly9tZWRpYS5leGFtcGxlLnRlc3Qvc2luZ2xlLm1wNA=="}}}`
	nestedBase64 := `{"code":0,"data":{"video_model":"` + base64.StdEncoding.EncodeToString([]byte(nestedModel)) + `"}}`

	for name, body := range map[string]string{
		"directArray":  directArray,
		"directMap":    directMap,
		"nestedBase64": nestedBase64,
	} {
		t.Run(name, func(t *testing.T) {
			singleCalls := 0
			d := sourceFixtureDownloader(t, func(r *http.Request) (*http.Response, error) {
				if r.URL.Path != hongguoSingleV5Path {
					t.Fatalf("expected primary single v5 path, got %s", r.URL.Path)
				}
				singleCalls++
				for _, header := range []string{"X-Khronos", "X-Helios", "X-Medusa", "X-Gorgon", "X-Argus", "X-Ladon", "X-Ss-Stub"} {
					if r.Header.Get(header) == "" {
						t.Fatalf("missing header %s", header)
					}
				}
				if r.Header.Get("X-Xs-From-Web") != "0" {
					t.Fatalf("unexpected X-Xs-From-Web=%q", r.Header.Get("X-Xs-From-Web"))
				}
				return sourceFixtureResponse(r, 200, body), nil
			})
			searchFixtureIdentity(d)
			media, err := d.resolveHongguoMobileMedia(context.Background(), "9001")
			if err != nil {
				t.Fatalf("single v5 primary failed: %v", err)
			}
			if media.URL != "https://media.example.test/single.mp4" || singleCalls != 1 {
				t.Fatalf("unexpected result url=%q calls=%d", media.URL, singleCalls)
			}
		})
	}
}

func TestHongguoNextEpisodePreloadUsesFallbackRoutes(t *testing.T) {
	var paths []string
	d := sourceFixtureDownloader(t, func(r *http.Request) (*http.Response, error) {
		paths = append(paths, r.URL.Path)
		switch r.URL.Path {
		case hongguoSingleV5Path, "/novel/player/multi_video_model/player/v1":
			return sourceFixtureResponse(r, 200, ""), nil
		case hongguoVideoTabPath:
			return sourceFixtureResponse(r, 200, videoTabFixtureModel("9001")), nil
		}
		t.Fatalf("unexpected path %s", r.URL.Path)
		return nil, nil
	})
	searchFixtureIdentity(d)
	ctx := context.WithValue(context.Background(), backgroundCatalogKey{}, true)
	ctx = context.WithValue(ctx, nativePreloadKey{}, true)
	media, err := d.resolveHongguoMobileMedia(ctx, "9001")
	if err != nil {
		t.Fatalf("next-episode preload should fall back on empty response: %v", err)
	}
	if media.URL != "https://media.example.test/test.mp4" {
		t.Fatalf("unexpected preload url %q", media.URL)
	}
	if len(paths) != 3 || paths[0] != hongguoSingleV5Path || paths[1] != "/novel/player/multi_video_model/player/v1" || paths[2] != hongguoVideoTabPath {
		t.Fatalf("unexpected preload route order: %v", paths)
	}
}
