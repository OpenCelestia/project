#ifndef __SC7I22_UMAP_H__
#define __SC7I22_UMAP_H__

/**
*@brief: create_umap_root_dir
*
*@param[in] struct sc7i22_dev *ak_cam
*@return: int
**/
int create_umap_root_dir(struct sc7i22_dev *dev);

/**
*@brief: remove_umap_root_dir
*
*@param[in] struct sc7i22_dev *ak_cam
*@return: void
**/
void remove_umap_root_dir(struct sc7i22_dev *dev);

/**
*@brief: umap_sc7i22_init
*
*@param[in] struct sc7i22_dev *ak_cam
*@return: int
**/
int umap_sc7i22_init(struct sc7i22_dev* dev);

/**
*@brief: umap_sc7i22_exit
*
*@param[in] struct sc7i22_dev *ak_cam
*@return: void
**/
int umap_sc7i22_exit(struct sc7i22_dev* dev);
#endif
