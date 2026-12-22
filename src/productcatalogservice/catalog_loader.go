// Copyright 2024 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

package main

import (
	"context"
	pb "github.com/GoogleCloudPlatform/microservices-demo/src/productcatalogservice/genproto"
	"github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/service/s3"
	"github.com/golang/protobuf/jsonpb"
	"io"
	"os"
	"time"
)

func loadCatalog(catalog *pb.ListProductsResponse) error {
	catalogMutex.Lock()
	defer catalogMutex.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	reader, err := openCatalog(ctx)
	if err != nil {
		return err
	}
	defer reader.Close()
	var next pb.ListProductsResponse
	if err := jsonpb.Unmarshal(reader, &next); err != nil {
		return err
	}
	catalog.Products = next.Products
	return nil
}

func openCatalog(ctx context.Context) (io.ReadCloser, error) {
	bucket := os.Getenv("CATALOG_S3_BUCKET")
	if bucket == "" {
		return os.Open("products.json")
	}
	key := os.Getenv("CATALOG_S3_KEY")
	if key == "" {
		key = "products.json"
	}
	cfg, err := config.LoadDefaultConfig(ctx)
	if err != nil {
		return nil, err
	}
	obj, err := s3.NewFromConfig(cfg).GetObject(ctx, &s3.GetObjectInput{Bucket: &bucket, Key: &key})
	if err != nil {
		return nil, err
	}
	return obj.Body, nil
}
