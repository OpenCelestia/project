#include <linux/proc_fs.h>
#include <linux/seq_file.h>
#include <linux/fs.h>
#include "ak_sc7i22.h"

#define UMAP_ROOT_NAME  "sc7i22_umap"

/**
*@brief: create_umap_root_dir
*
*@param[in] struct ak_camera_dev *ak_cam
*@return: int
**/
int create_umap_root_dir(struct sc7i22_dev *dev)
{
    dev->umap_root_dir = proc_mkdir(UMAP_ROOT_NAME, NULL);
    if (dev->umap_root_dir)
        return 0;
    return -ENOMEM;
}

/**
*@brief: remove_umap_root_dir
*
*@param[in] struct ak_camera_dev *ak_cam
*@return: void
**/
void remove_umap_root_dir(struct sc7i22_dev *dev)
{
    remove_proc_entry(UMAP_ROOT_NAME, NULL);
    dev->umap_root_dir = NULL;
}


#define BLANK_SPACE seq_printf(m, "%s", "  ")

/**
 * @brief 
 * 
 * @param ak_qs 
 * @param m 
 */
static void sc7i22_umap_print(
    struct sc7i22_dev* dev, struct seq_file *m)
{
        seq_printf(m, "%10s", "missing cnt");

        seq_printf(m, "%s", "\n");//new line

        seq_printf(m, "%10d", dev->missing_cnt);

        seq_printf(m, "%s", "\n");//new line

        seq_printf(m, "%10s", "full_cover_cnt cnt");

        seq_printf(m, "%s", "\n");//new line

        seq_printf(m, "%10d", dev->full_cover_cnt);

        seq_printf(m, "%s", "\n");//new line

        seq_printf(m, "%10s", "irq_timeout cnt");

        seq_printf(m, "%s", "\n");//new line

        seq_printf(m, "%10d", dev->irq_timeout_cnt);

        seq_printf(m, "%s", "\n");//new line

        BLANK_SPACE;
}/* end of func */

 /**
 *
 *@brief: show /proc/quick_start
 *
 *@param[in] struct seq_file *m
 *@param[in] void *
 *@return: 0 : success, others : fail
 **/
static int sc7i22_proc_show(struct seq_file *m, void *v)
{
    struct sc7i22_dev* dev = m->private;

    sc7i22_umap_print(dev, m);

    return 0;
}

/**
 * @brief 
 * 
 * @param inode 
 * @param filp 
 * @return int 
 */
static int sc7i22_proc_open(struct inode *inode, struct file *filp)
{
    return single_open(filp, sc7i22_proc_show, PDE_DATA(inode));
}

static const struct proc_ops sc7i22_proc_operations = {
    .proc_open       = sc7i22_proc_open,
    .proc_read       = seq_read,
    .proc_lseek     = seq_lseek,
    .proc_release    = seq_release,
};

/**
 * @brief 
 * 
 * @param ak_qs 
 * @return int 
 */
int umap_sc7i22_init(struct sc7i22_dev* dev)
{
    char name[20];

    if (!dev) {
        pr_err("%s ak_qs is NULL\n", __func__);
        return -ENOMEM;
    }

    if (!dev->umap_root_dir) {
        pr_err("%s umap_root_dir is NULL\n", __func__);
        return -ENOMEM;
    }

    sprintf(name, "stat");

    dev->umap_root_dir = proc_create_data(
            name,
            0,
            dev->umap_root_dir,
            &sc7i22_proc_operations,
            dev
            );

    if (!dev->umap_root_dir) {
        pr_err("%s proc_create fail\n", __func__);
        return -ENOMEM;
    }

    return 0;
}

/**
 * @brief z 
 * 
 * @param ak_qs 
 * @return int 
 */
int umap_sc7i22_exit(struct sc7i22_dev* dev)
{
    if (dev == NULL)
        return -ENOMEM;

    if (dev->umap_root_dir) {
        proc_remove(dev->umap_root_dir);
        dev->umap_root_dir = NULL;
    }

    return 0;
}

MODULE_LICENSE("GPL v2");